import Darwin
import Foundation
import HeadroomKit

/// Reads harness transcripts for task tracking and appends what it sees to
/// `tasks/observed/<run>.jsonl` (source `harness`). It costs the agents nothing and works when
/// they report nothing.
///
/// Claude Code: `<project>/<session>.jsonl`, its agents in `<session>/subagents/agent-<id>.jsonl`
/// beside `agent-<id>.meta.json`, workflow agents in `subagents/workflows/<runId>/`. Codex:
/// `rollout-*.jsonl`. Only the paths handed over are read, from a saved byte offset.
///
/// A session becomes a run only once it spawns something (Agent, a T3 Code delegate, a Workflow),
/// keeps a plan list of two or more items in the harness's own plan tool, or the agent has
/// declared tasks in it (a journal file exists). An attempt tagged `[hr:RUN:PATH]` lands in RUN.
/// A delegate's child session, found by its first message matching the brief (and its harness
/// matching the delegate's provider), works for the delegate: its activity, tokens, questions and
/// end are the delegate's, its agents hang under it, and it is no run of its own.
///
/// Ends: an agent ends on its tool result when it ran in the foreground, on the harness's
/// `<task-notification>` when in the background, on its transcript's final `end_turn`, or when
/// its meta file says `finished`; a foreground agent still running when the person interrupts
/// the turn ends `interrupted`. A workflow agent ends when it calls `StructuredOutput`, a
/// workflow on its notification or its `workflows/<runId>.json`. A delegate ends on T3 Code's
/// "Delegated task … [status]:" message to the parent, a `task_status` result, or its child's turn
/// ending (Codex `task_complete`, `turn_aborted` as interrupted or an error; Claude Code
/// `end_turn`). An orchestrator's `end_turn` or the person interrupting it is `run.stop`; its
/// next reply is `run.resume`.
///
/// Questions: the harness's question tool (`AskUserQuestion`, `ExitPlanMode`, Codex
/// `request_user_input`) with no result yet is a `task.wait` for `input`, with the question and
/// its answers: the run's own for the main session, the attempt's for a subagent or a delegate's
/// child. Its result is `run.resume` (or the attempt's activity). A usage-limit message is a
/// `task.wait` for `limit`. The main session's plan list (`TodoWrite`, `TaskCreate`/`TaskUpdate`,
/// Codex `update_plan`, the desktop app's plan tool) is mirrored whole as `plan.mirror`.
///
/// No prompt, message or tool output is written: only labels agents wrote (descriptions,
/// delegate titles, questions, their answers' labels, plan titles), the harness's limit message,
/// agent types, models, the project directory's name, and on `run.meta` the session's title as
/// Claude Code or Codex keeps it (its own, or one the person set with `/rename`), and, staying on
/// this Mac, the working folder, the app the session runs in, and the git repo and branch.
/// The session title syncs as the run's title only with "Include task names" on.
public actor TaskObserver {
    public struct Report: Sendable {
        public var filesRead = 0
        public var bytes: Int64 = 0
        public var events = 0
    }

    /// Counts over what has been written, for `tasks-scan`.
    public struct Summary: Sendable {
        public var runs = 0
        public var attempts: [TaskAttemptKind: Int] = [:]
        public var delegates = 0
        public var delegatesBound = 0
        public var tagged = 0
    }

    public static let activityInterval: TimeInterval = 30
    /// How far back a first start looks.
    public static let firstLook: TimeInterval = 86400
    static let keep: TimeInterval = 7 * 86400
    /// The state is written at most this often; `flush()` writes it now.
    static let saveInterval: TimeInterval = 30
    /// The Claude desktop app, by the `entrypoint` its sessions' lines carry.
    static let desktopHost = "com.anthropic.claudefordesktop"

    /// A root as given and as `realpath` has it: enumerators and FSEvents report `/private/var` for
    /// `/var`, and a file has one key whichever way it's named.
    private typealias Root = (given: String, real: String)

    public let roots: LogRoots
    public let home: URL
    private let claudeRoots: [Root]
    private let codexRoots: [Root]
    private let codexIndexPaths: [String]
    /// An entry with a nil value is a lookup that found no remote.
    private var claudeRepos: [String: String?] = [:]
    private let now: @Sendable () -> Date
    var state: ObserverState
    private var changed = false
    private var savedAt: Double = 0
    /// Attempts and sessions, by key, with throttled activity still to write.
    private var pending: Set<String> = []
    /// Those something was seen of since the last write.
    private var touched: Set<String> = []

    public init(roots: LogRoots = .standard(), home: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.roots = roots
        self.home = home
        self.now = now
        func real(_ root: URL) -> Root {
            let real = realpath(root.path, nil)
            defer { free(real) }
            return (root.path, real.map { String(cString: $0) } ?? root.path)
        }
        claudeRoots = roots.claude.map(real)
        codexRoots = roots.codex.map(real)
        codexIndexPaths = Set(roots.codex.map {
            $0.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("session_index.jsonl").path
        }).sorted()
        let saved = (try? Data(contentsOf: Self.stateURL(home: home))).flatMap { try? PropertyListDecoder().decode(ObserverState.self, from: $0) }
        state = saved.flatMap { $0.version == ObserverState.currentVersion ? $0 : nil } ?? ObserverState()
    }

    public static func stateURL(home: URL) -> URL { TaskJournal.directory(home: home).appendingPathComponent("observer.plist") }

    /// Whether the observer has never saved: the first start looks back only `firstLook`.
    public var isFresh: Bool { state.files.isEmpty }

    // MARK: Entry points

    /// Every transcript under the roots modified since `since` (and any known one that grew).
    public func scan(since: Date) -> Report {
        var paths: [String] = []
        let cutoff = since.timeIntervalSince1970
        for root in roots.claude + roots.codex {
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in e {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
                if values?.isDirectory == true {
                    // Tool output and worktrees hold no transcripts.
                    if url.lastPathComponent == "tool-results" || url.lastPathComponent == "scripts" { e.skipDescendants() }
                    continue
                }
                guard url.pathExtension == "jsonl" else { continue }
                let m = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
                if m >= cutoff || (identify(url.path).flatMap { state.files[$0.path] }.map { m > $0.mtime || needsRunMetadata($0) } ?? false) {
                    paths.append(url.path)
                }
            }
        }
        return ingest(paths: paths)
    }

    /// Reads what's new in `paths` (from FSEvents), then writes the events that follow.
    public func ingest(paths: [String]) -> Report {
        var report = Report()
        let work = Dictionary(paths.compactMap(identify).map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        // Main transcripts first, so spawns are known before the agents they made.
        for t in work.values.sorted(by: { ($0.file.agent == nil ? 0 : 1, $0.path) < ($1.file.agent == nil ? 0 : 1, $1.path) }) { read(t, into: &report) }
        readCodexIndexes()
        refreshMetas(sessions: Set(touched.compactMap { ObserverState.session($0) ?? state.attempts[$0]?.session }))
        bind()
        return finish(report)
    }

    /// The slow timer reads titles, looks for agent and workflow results, and writes activity that's due.
    public func poll() -> Report {
        readCodexIndexes()
        refreshMetas(sessions: nil)
        touched.formUnion(pending)
        return finish(Report())
    }

    private func finish(_ report: Report) -> Report {
        var report = report
        report.events = publish()
        save()
        return report
    }

    /// Whether something may change without a new transcript write.
    public var needsPolling: Bool {
        let wall = now().timeIntervalSince1970
        let recent = wall - 6 * 3600
        if !pending.isEmpty { return true }
        // A thread title can arrive after the final rollout write, outside the watched log roots.
        if state.sessions.values.contains(where: { $0.harness == "codex" && $0.boundTo == nil && $0.out.run != nil
            && $0.lastAt > wall - 3600 }) { return true }
        return state.attempts.values.contains { a in
            a.lastAt > recent && (a.meta != nil || a.kind == .workflow) && effective(a).end == nil
        }
    }

    /// Sessions that work for a delegate: not runs of their own.
    public var boundChildren: Set<String> { Set(state.sessions.values.filter { $0.boundTo != nil }.map(\.id)) }

    public func summary() -> Summary {
        var s = Summary()
        var runs: Set<String> = []
        for a in state.attempts.values {
            guard let run = a.out.run else { continue }
            runs.insert(run)
            s.attempts[a.kind, default: 0] += 1
            if a.kind == .delegate { s.delegates += 1; if a.child != nil { s.delegatesBound += 1 } }
            if liveTag(a) != nil { s.tagged += 1 }
        }
        for sess in state.sessions.values where sess.out.run != nil && sess.boundTo == nil {
            runs.insert(sess.id)
            s.attempts[.session, default: 0] += 1
        }
        s.runs = runs.count
        return s
    }

    // MARK: Reading files

    /// A transcript: its real path, a cursor for it, and the workflow run it's part of.
    private typealias Transcript = (path: String, file: TranscriptFile, workflow: String?)

    /// What a path is, from where it lies under the roots; nil for anything but a transcript.
    private func identify(_ path: String) -> Transcript? {
        func parts(under roots: [Root]) -> (path: String, parts: [String])? {
            for root in roots {
                for form in [root.given, root.real] where path.hasPrefix(form + "/") {
                    let rest = path.dropFirst(form.count + 1)
                    return (root.real + "/" + rest, rest.split(separator: "/").map(String.init))
                }
            }
            return nil
        }
        guard path.hasSuffix(".jsonl") else { return nil }
        if let (path, parts) = parts(under: codexRoots) { return parts.last!.hasPrefix("rollout-") ? (path, TranscriptFile(role: .codex), nil) : nil }
        guard let (path, parts) = parts(under: claudeRoots) else { return nil }
        let name = String(parts.last!.dropLast(6)), isAgent = parts.count > 2 && parts[2] == "subagents" && name.hasPrefix("agent-")
        var file: TranscriptFile
        switch parts.count {
        case 2: file = TranscriptFile(role: .session, session: name)
        case 4 where isAgent: file = TranscriptFile(role: .agent, session: parts[1])
        case 6 where isAgent && parts[3] == "workflows": file = TranscriptFile(role: .workflowAgent, session: parts[1])
        default: return nil
        }
        guard let session = file.session, TaskRunID.sanitize(session) == session else { return nil }
        if isAgent { file.agent = "agent:" + name.dropFirst(6) }
        return (path, file, file.role == .workflowAgent ? parts[4] : nil)
    }

    private func needsRunMetadata(_ file: TranscriptFile) -> Bool {
        file.readRunMetadata == nil && file.offset > 0 && (file.role == .session || file.role == .codex)
    }

    private func read(_ transcript: Transcript, into report: inout Report) {
        let path = transcript.path, stem = String(path.dropLast(6)), known = state.files[path]
        guard let st = LogFileReader.fileStat(path) else { return }
        var file = known ?? transcript.file
        if let known, known.inode != st.st_ino || known.offset > st.st_size {
            // Replaced or cut short: it is read again from the start, so what it added to its
            // owner's tokens goes first. (Codex totals are running maximums and need no undoing.)
            if known.role != .codex, let owner = transcript.file.owner { state[owner]?.tokens = 0 }
            file = transcript.file
        }
        file.inode = st.st_ino
        if file.role != .codex, let session = file.session {
            // Agents can be read before their session's own file; the directory is the same either way.
            let dir = file.role == .session ? stem : path.components(separatedBy: "/subagents/").first
            if state.sessions[session] == nil {
                state.sessions[session] = SessionRec(id: session, harness: "claude-code", dir: dir, startedAt: st.mtime, lastAt: 0)
            }
            if file.role == .session { state.sessions[session]?.dir = dir }
            if let key = file.agent, known == nil {
                var a = state.attempts[key] ?? AttemptRec(
                    key: key, kind: .agent, session: session, spawner: transcript.workflow.map { "workflow:" + $0 } ?? "session:" + session,
                    provider: "claude", startedAt: st.mtime, lastAt: 0)
                a.meta = stem + ".meta.json"
                state.attempts[key] = a
                touch(key)
            }
        }
        readLines(path, st, &file, into: &report)
        // The meta file's `finished` is read after the lines, so the end lands on the last of them.
        if known == nil, let key = file.agent { readMeta(key) }
    }

    /// Reads the lines past the cursor, up to the last whole one.
    private func readLines(_ path: String, _ st: stat, _ file: inout TranscriptFile, into report: inout Report) {
        let consumed = Int(file.offset), length = Int(st.st_size)
        let backfill = needsRunMetadata(file)
        changed = true
        if backfill || length > consumed {
            let end = LogFileReader.withMapped(path, length: length) { base in
                let end = LogFileReader.lastLineEnd(base, from: consumed, to: length)
                if backfill { readRunMetadata(base, consumed, &file) }
                // The last tool-result line with nothing after it: only its time can still matter.
                var quiet: JSONValue?
                LogFileReader.forEachLine(base, from: consumed, to: end) { at, count in
                    let line = JSONValue(base + at, count)
                    if file.role == .codex { return codexLine(line, &file) }
                    switch claudeLine(line, &file) {
                    case .activity: quiet = line
                    case .read: quiet = nil
                    case .skipped: break
                    }
                }
                // Claude Code writes the time right after `message`, whose strings can't hold an
                // unescaped match. One past the file's own can only come from inside a tool's output.
                if let at = quiet?.strings(after: "\"timestamp\":\"", limit: 40).first(where: { _ in true })?.time {
                    claudeWork(file, at: at > st.mtime + 1 ? st.mtime : at, works: true)
                }
                return end
            }
            guard let end else { return }
            report.filesRead += 1
            report.bytes += Int64(end - (backfill ? 0 : consumed))
            file.offset = Int64(end)
            file.readRunMetadata = true
        }
        file.mtime = st.mtime
        state.files[path] = file
    }

    /// A cursor older than the run metadata: what the lines already read say of it.
    private func readRunMetadata(_ base: UnsafePointer<UInt8>, _ consumed: Int, _ file: inout TranscriptFile) {
        var done = false
        LogFileReader.forEachLine(base, from: 0, to: consumed) { at, count in
            let line = JSONValue(base + at, count)
            if file.role == .session, let session = file.session { claudeMetadata(line, session: session) }
            // A rollout's first `session_meta` is all it has.
            if file.role == .codex, !done, line.prefix(220).contains("\"type\":\"session_meta\"") {
                codexMetadata(line, &file)
                done = true
            }
        }
        if let owner = file.owner { touch(owner) }
    }

    // MARK: Attempts

    /// Ends the attempt a spawning call made, or holds the end until that attempt is known.
    func end(spawn id: String, at: Double, _ outcome: TaskAttemptOutcome) {
        if let key = state.spawns[id]?.attempt { return end(key, at: at, outcome) }
        state.spawns[id]?.endedAt = at
        state.spawns[id]?.outcome = outcome
    }

    func end(_ key: String, at: Double, _ outcome: TaskAttemptOutcome) {
        guard var a = state.attempts[key] else { return }
        // An error stands against a later plain end at the same moment.
        if let e = a.endedAt, e >= at, a.outcome == .error || outcome == .ok { return }
        (a.endedAt, a.outcome) = (max(at, a.endedAt ?? 0), outcome)
        state.attempts[key] = a
        touch(key)
        if a.kind == .workflow {
            for other in state.attempts.values where other.spawner == key { touch(other.key) }
        }
    }

    /// Fills an agent from the call that spawned it.
    func link(_ key: String, to toolUseID: String) {
        guard var a = state.attempts[key], let sp = state.spawns[toolUseID] else { return }
        state.spawns[toolUseID]?.attempt = key
        a.toolUseID = toolUseID
        a.spawner = sp.spawner
        a.title = sp.title ?? a.title
        a.agentType = sp.agentType ?? a.agentType
        a.model = a.model ?? sp.model
        a.tag = sp.tag ?? a.tag
        a.startedAt = min(a.startedAt, sp.at)
        if a.lastAt < sp.at { a.lastAt = sp.at }
        state.attempts[key] = a
        if let e = sp.endedAt { end(key, at: e, sp.outcome ?? .ok) }
        foregroundWork(key, at: a.lastAt)
        touch(key)
    }

    /// A foreground agent at work is its session at work: the session is waiting on its result.
    /// (Older Claude Code wrote this as progress lines in the session's own transcript.)
    func foregroundWork(_ key: String, at: Double) {
        guard at > 0, let a = state.attempts[key], a.kind == .agent, a.endedAt == nil, let spawn = a.toolUseID.flatMap({ state.spawns[$0] }),
              spawn.tool == .agent, spawn.resultAt == nil, spawn.spawner == "session:" + a.session,
              let s = state.sessions[a.session], s.stoppedAt == nil, at > s.lastAt else { return }
        state.sessions[a.session]?.worked(at: at)
        touch("session:" + a.session)
    }

    static func planStatus(_ raw: String?) -> TaskPlanItem.Status {
        switch raw?.lowercased() {
        case "in_progress", "in-progress", "inprogress", "active", "running": .inProgress
        case "completed", "complete", "done": .completed
        case "cancelled", "canceled", "deleted", "skipped": .cancelled
        default: .pending
        }
    }

    // MARK: Files beside the transcripts

    /// The titles Codex gave its sessions: one JSON object a line, the last one for a session standing.
    /// Read in blocks rather than mapped: Codex can cut this file short in place.
    private func readCodexIndexes() {
        for path in codexIndexPaths {
            guard let (handle, st) = openRegularFile(path) else { continue }
            let size = UInt64(st.st_size)
            var index = state.codexIndexes?[path] ?? CodexSessionIndex(device: 0, inode: 0)
            if index.device != Int64(st.st_dev) || index.inode != st.st_ino || index.size > st.st_size {
                index = CodexSessionIndex(device: Int64(st.st_dev), inode: st.st_ino)
            } else if index.size == st.st_size {
                continue
            }
            var position = index.offset, rest = Data()
            guard (try? handle.seek(toOffset: position)) != nil else { continue }
            while position < size, let block = try? handle.read(upToCount: Int(min(size - position, 64 * 1024))), !block.isEmpty {
                position += UInt64(block.count)
                rest.append(block)
                let lines = rest.split(separator: 0x0A, omittingEmptySubsequences: false)
                for line in lines.dropLast() where line.count <= Self.maxIndexLine {
                    guard let entry = jsonObject(line), let id = entry["id"] as? String, TaskRunID.sanitize(id) == id,
                          let title = TaskText.title(entry["thread_name"] as? String) else { continue }
                    if index.titles.updateValue(title, forKey: id) != title, state.sessions[id]?.harness == "codex" { touch("session:" + id) }
                }
                if lines.count > 1 { index.offset = position - UInt64(lines.last!.count) }
                // Enough of a line still to come to know whether it's too long.
                rest = Data(lines.last!.prefix(Self.maxIndexLine + 1))
            }
            guard position == size else { continue }
            index.size = st.st_size
            state.codexIndexes = (state.codexIndexes ?? [:]).merging([path: index]) { $1 }
            changed = true
        }
    }

    private static let maxIndexLine = 16 * 1024

    /// Reads an agent's meta file: its label and type, the call that spawned it, and whether it finished.
    private func readMeta(_ key: String) {
        guard var a = state.attempts[key], let path = a.meta, let json = FileManager.default.contents(atPath: path).flatMap(jsonObject) else { return }
        // A running agent's meta has no `finished` key; it appears, true, when the agent ends
        // (seen on Claude Code 2.1.322), so keep reading until then. Workflow agents' meta never
        // gets one: nothing more to learn from it.
        let finished = json["finished"] as? Bool == true
        if finished || path.contains("/subagents/workflows/") { a.meta = nil }
        if let label = json["description"] as? String {
            a.title = a.title ?? Self.untagged(label)
            a.tag = a.tag ?? TaskRef.firstTag(in: label)?.description
        }
        a.agentType = a.agentType ?? json["agentType"] as? String
        a.model = a.model ?? json["model"] as? String
        // The call that spawned it; if that line isn't read yet, `spawned` links them when it is.
        let started = a.startedAt, call = a.toolUseID == nil ? json["toolUseId"] as? String : nil
        a.toolUseID = a.toolUseID ?? call
        state.attempts[key] = a
        touch(key)
        if let call { link(key, to: call) }
        if finished, let a = state.attempts[key], a.endedAt == nil { end(key, at: max(a.lastAt, started), .ok) }
    }

    /// Meta files of unfinished agents and results of unfinished workflows, for the given
    /// sessions (nil: all recent).
    private func refreshMetas(sessions: Set<String>?) {
        let recent = now().timeIntervalSince1970 - 6 * 3600
        for a in state.attempts.values where effective(a).end == nil && (sessions?.contains(a.session) ?? (a.lastAt > recent)) {
            if a.meta != nil { readMeta(a.key) }
            if a.kind == .workflow, let path = a.workflowFile, let json = FileManager.default.contents(atPath: path).flatMap(jsonObject),
               let status = json["status"] as? String, status != "running" {
                end(a.key, at: max(LogFileReader.fileStat(path)?.mtime ?? 0, a.lastAt), status == "completed" ? .ok : .error)
            }
        }
    }

    // MARK: Binding delegates to their sessions

    /// Children start after their delegate (within half an hour) in the harness the delegate asked
    /// for; among delegates with the same brief, the latest one before the child wins, so a
    /// retried brief binds in order. The same brief sent to Codex and to Claude binds each child
    /// to its own.
    private func bind() {
        var open = state.attempts.values.filter { $0.kind == .delegate && $0.child == nil && $0.brief != nil }
        guard !open.isEmpty else { return }
        let children = state.sessions.values.filter { $0.boundTo == nil && !($0.candidates ?? []).isEmpty }.sorted { $0.startedAt < $1.startedAt }
        for c in children {
            let set = Set(c.candidates!)
            guard let d = open.filter({ set.contains($0.brief!) && $0.session != c.id && Self.provider($0.provider, runs: c.harness)
                    && $0.startedAt <= c.startedAt + 5 && c.startedAt - $0.startedAt < 1800 })
                .max(by: { $0.startedAt < $1.startedAt }) else { continue }
            open.removeAll { $0.key == d.key }
            state.attempts[d.key]?.child = c.id
            state.attempts[d.key]?.brief = nil
            state.sessions[c.id]?.boundTo = d.key
            state.sessions[c.id]?.candidates = nil
            touch(d.key)
            // Its agents move under the delegate, into the delegate's run.
            for a in state.attempts.values where a.session == c.id { touch(a.key) }
        }
    }

    /// Whether a delegate's provider (`codex`, `claude`, or unknown: any) runs sessions of `harness`.
    static func provider(_ provider: String?, runs harness: String) -> Bool {
        switch provider {
        case "codex": harness == "codex"
        case "claude": harness == "claude-code"
        case "gemini": false
        default: true
        }
    }

    // MARK: Writing events

    /// Marks a session or attempt for the next write. A bound child's changes are its delegate's.
    func touch(_ key: String) {
        changed = true
        touched.insert(key)
        if let delegate = ObserverState.session(key).flatMap({ state.sessions[$0]?.boundTo }) { touched.insert(delegate) }
    }

    /// When an attempt last moved, its tokens, and how it ended (nil while active). A delegate's
    /// come from its child; anything that moved after its end is active again.
    func effective(_ a: AttemptRec) -> (last: Double, tokens: Int64, end: Double?, outcome: TaskAttemptOutcome?) {
        var last = a.lastAt, tokens = a.tokens, end = a.endedAt, outcome = a.outcome
        if a.kind == .delegate, let cid = a.child, let c = state.sessions[cid] {
            last = max(last, c.lastAt)
            tokens = c.tokens
            // The child's turn ending ends the delegate, unless the parent heard of an end since.
            if let stop = c.stoppedAt, end == nil || stop > end! { end = stop; outcome = c.interrupted == true ? .interrupted : c.aborted ? .error : .ok }
        }
        if a.kind == .agent, end == nil, let w = a.spawner, w.hasPrefix("workflow:"), let wf = state.attempts[w], let e = wf.endedAt {
            end = max(e, last); outcome = wf.outcome
        }
        if let e = end, last > e + 1 { end = nil; outcome = nil }
        return (last, tokens, end, outcome)
    }

    /// The run an attempt's events go to: its tag's, else its spawner's.
    private func run(of key: String, depth: Int = 0) -> String? {
        if let session = ObserverState.session(key) {
            guard let delegate = state.sessions[session]?.boundTo, depth < 16 else { return session }
            return run(of: delegate, depth: depth + 1)
        }
        guard let a = state.attempts[key] else { return nil }
        if let tag = liveTag(a) { return tag.run }
        guard depth < 16, let spawner = a.spawner, spawner != key else { return a.session }
        return run(of: spawner, depth: depth + 1) ?? a.session
    }

    /// An attempt's tag, if it names a run an agent has declared tasks in (its journal exists).
    /// A prompt that only talks about tags ("put [hr:RUN:PATH] in the description") must not
    /// invent a run or a task.
    private func liveTag(_ a: AttemptRec) -> TaskRef? { a.tag.flatMap(TaskRef.init).flatMap { hasJournal($0.run) ? $0 : nil } }

    private func hasJournal(_ run: String) -> Bool {
        FileManager.default.fileExists(atPath: TaskJournal.url(run: run, stream: .journal, home: home).path)
    }

    private func publish() -> Int {
        // What this pass marks as written is taken back if the journal can't take it (a full
        // disk, a folder that can't be made): the next pass writes it again.
        let before = (state, pending, touched)
        let wall = now().timeIntervalSince1970
        var events: [TaskEvent] = []
        func event(_ at: Double, _ run: String, _ op: TaskEvent.Op) { events.append(TaskEvent(at: Date(timeIntervalSince1970: at), run: run, source: .harness, op: op)) }
        /// Writes the trail up to `last`, then the latest activity (at `stamp`) if anything moved
        /// and it is `urgent` or due, or `always`; activity that waits is `pending`.
        func activity(_ t: inout some Tracked, _ key: String, run: String, last: Double, tokens: Int64, urgent: Bool, always: Double? = nil) {
            for at in t.trail ?? [] where at > (t.out.activityAt ?? -1) && at < last { event(at, run, .activity(attempt: key, at: nil, tokens: nil)) }
            (t.trail, t.trailFrom) = (nil, nil)
            let moved = last > (t.out.activityAt ?? -1) || tokens != (t.out.tokens ?? 0)
            if moved || always != nil, urgent || always != nil || wall - (t.out.wall ?? 0) >= Self.activityInterval {
                let stamp = max(last, always ?? 0)
                event(stamp, run, .activity(attempt: key, at: nil, tokens: tokens > 0 ? tokens : nil))
                (t.out.activityAt, t.out.tokens, t.out.wall) = (stamp, tokens, wall)
                pending.remove(key)
            } else if moved {
                pending.insert(key)
            }
        }
        func wait(for q: PendingQuestion?, _ t: inout some Tracked, run: String, attempt: String? = nil) {
            guard let q, q.answeredAt == nil, t.out.question != q.id else { return }
            event(q.at, run, .wait(task: nil, attempt: attempt, reason: .input, note: q.text, options: q.options.isEmpty ? nil : q.options))
            t.out.question = q.id
        }
        func limit(_ limited: (any Tracked)?, _ t: inout some Tracked, run: String, attempt: String? = nil) {
            guard let limited, let at = limited.limitAt, at > t.out.limitAt ?? 0 else { return }
            event(at, run, .wait(task: nil, attempt: attempt, reason: .limit, note: limited.limitNote))
            t.out.limitAt = at
        }
        func key(_ fields: [String?]) -> String { fields.map { $0 ?? "" }.joined(separator: "\u{1F}") }

        for id in touched.sorted() {
            guard var a = state.attempts[id], a.lastAt > 0, let run = run(of: id), TaskRunID.sanitize(run) == run else { continue }
            if state.sessions[run]?.spawned == false {
                state.sessions[run]?.spawned = true
                touched.insert("session:" + run)
            }
            let seen = effective(a)
            if let old = a.out.run, old != run, a.out.endedAt == nil {
                // Its run changed (a tag's plan was declared late): close it where it was, or it
                // stays "running" there for good.
                event(max(seen.last, a.startedAt), old, .attemptEnd(attempt: id, outcome: .ok))
            }
            if a.out.run != run { a.out = Emitted(run: run) }
            // A bound child session's spawns hang under the delegate.
            let parent = a.spawner.map { spawner in ObserverState.session(spawner).flatMap { state.sessions[$0]?.boundTo } ?? spawner }
            let tag = liveTag(a)?.description
            let spec = TaskEvent.AttemptSpec(key: id, kind: a.kind, agentType: a.agentType, model: a.model, provider: a.provider,
                                             tag: tag, parentKey: parent, title: a.title)
            let specKey = key([a.kind.rawValue, a.agentType, a.model, a.provider, tag, parent, a.title])
            if a.out.spec != specKey {
                event(a.startedAt, run, .attempt(spec))
                a.out.spec = specKey
            }
            if seen.end == nil, a.out.endedAt != nil {
                // Moving again after its end: a later upsert reopens it.
                event(seen.last, run, .attempt(spec))
                (a.out.endedAt, a.out.outcome) = (nil, nil)
            }
            // Its own question and limit, or its child session's when it's a delegate.
            let child = a.kind == .delegate ? a.child.flatMap { state.sessions[$0] } : nil
            let question = a.question ?? child?.question
            let answeredAt = a.out.question == nil ? nil : question?.answeredAt
            if question?.answeredAt != nil {
                a.out.question = nil
                if a.question != nil { a.question = nil } else if let child { state.sessions[child.id]?.question = nil }
            }
            let ending = seen.end != nil && (a.out.endedAt != seen.end || a.out.outcome != seen.outcome)
            // An answer is written at once: it clears the wait.
            activity(&a, id, run: run, last: seen.last, tokens: seen.tokens, urgent: ending, always: answeredAt)
            if seen.end == nil {
                if let at = a.waitAt, at > a.out.waitAt ?? 0 {
                    event(at, run, .wait(task: nil, attempt: id, reason: .input, note: nil))
                    a.out.waitAt = at
                }
                wait(for: question, &a, run: run, attempt: id)
                limit(a.limitAt == nil ? child : a, &a, run: run, attempt: id)
            } else if ending, let end = seen.end {
                event(end, run, .attemptEnd(attempt: id, outcome: seen.outcome ?? .ok))
                (a.out.endedAt, a.out.outcome) = (end, seen.outcome)
            }
            state.attempts[id] = a
        }

        for id in touched.sorted() {
            guard let sid = ObserverState.session(id), var s = state.sessions[sid], s.boundTo == nil, s.lastAt > 0, TaskRunID.sanitize(sid) == sid,
                  let provider = TaskLimits.provider(named: s.harness)?.rawValue else { continue }
            // A question answered before anything was written for it is nothing to tell.
            if s.question?.answeredAt != nil, s.out.question == nil {
                s.question = nil
                state.sessions[sid] = s
            }
            let planned = (s.plan?.count ?? 0) >= 2 || s.out.plan != nil
            guard s.spawned || planned || hasJournal(sid) else { continue }
            if s.out.run != sid { s.out = Emitted(run: sid) }
            if s.harness == "codex" { s.sessionTitle = codexIndexPaths.lazy.compactMap { self.state.codexIndexes?[$0]?.titles[sid] }.first ?? s.sessionTitle }
            if s.harness == "claude-code", let cwd = s.cwd, claudeRepos[sid] == nil { claudeRepos[sid] = .some(TaskGit.repository(at: cwd)) }
            let title = s.customTitle ?? s.sessionTitle, repo = claudeRepos[sid] ?? s.repo
            let found = [title, repo, s.branch]
            let metaKey = key([s.project, s.harness, s.host, s.cwd] + (found.contains { $0 != nil } ? found : []))
            if !state.metaRuns.contains(sid) || s.out.meta != metaKey {
                let at = s.out.metaAt ?? s.startedAt
                event(at, sid, .meta(title: nil, project: s.project, harness: s.harness, host: s.host, cwd: s.cwd,
                                     sessionTitle: title, repo: repo, branch: s.branch))
                state.metaRuns.insert(sid)
                (s.out.meta, s.out.metaAt) = (metaKey, at)
            }
            let specKey = key([s.model, provider])
            if s.out.spec != specKey {
                event(s.startedAt, sid, .attempt(.init(key: id, kind: .session, model: s.model, provider: provider)))
                s.out.spec = specKey
            }
            if let plan = s.plan, planned {
                let planKey = plan.map { key([$0.id, $0.title, $0.status.rawValue]) }.joined(separator: "\u{1E}")
                if s.out.plan != planKey {
                    event(s.planAt ?? s.lastAt, sid, .planMirror(items: plan.map { TaskPlanItem(id: $0.id, title: $0.title, status: $0.status) }, tool: s.planTool))
                    s.out.plan = planKey
                }
            }
            let stopped = s.stoppedAt != nil
            activity(&s, id, run: sid, last: s.lastAt, tokens: s.tokens, urgent: stopped != s.outStopped)
            if let at = s.question?.answeredAt {
                // Answered: the run works again. Any written question is past, whichever it was.
                event(at, sid, .resume)
                (s.out.question, s.question) = (nil, nil)
            }
            wait(for: s.question, &s, run: sid)
            limit(s, &s, run: sid)
            if stopped != (s.outStopped ?? false) { event(s.stoppedAt ?? s.lastAt, sid, stopped ? .stop(blocked: false) : .resume) }
            s.outStopped = stopped
            state.sessions[sid] = s
        }
        touched = []
        guard !events.isEmpty else { return 0 }
        do {
            try TaskJournal.append(events, stream: .observed, home: home)
        } catch {
            // Some may have gone out before it failed; written again, they fold to the same thing.
            (state, pending, touched) = before
            return 0
        }
        changed = true
        return events.count
    }

    // MARK: Saving

    /// Writes the state now if anything changed (on quit, and after a one-off scan).
    public func flush() { save(force: true) }

    /// A crash between saves costs only repeated events, which fold to the same thing.
    private func save(force: Bool = false) {
        prune()
        let t = now().timeIntervalSince1970
        guard changed, force || t - savedAt >= Self.saveInterval else { return }
        savedAt = t
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(state) else { return }
        changed = (try? writeAtomically(data, to: Self.stateURL(home: home), mode: 0o600)) == nil
    }

    /// Hourly: forgets what's a week old, spawns after a day, and child fingerprints after a day.
    private func prune() {
        let t = now().timeIntervalSince1970
        guard t - state.prunedAt > 3600 else { return }
        state.prunedAt = t
        let week = t - Self.keep, day = t - 86400
        state.sessions = state.sessions.filter { $0.value.lastAt >= week || $0.value.lastAt == 0 && $0.value.startedAt >= week }
        claudeRepos = claudeRepos.filter { state.sessions[$0.key] != nil }
        for (id, s) in state.sessions where s.candidates != nil && s.startedAt < day { state.sessions[id]?.candidates = nil }
        state.attempts = state.attempts.filter { $0.value.lastAt >= week }
        state.spawns = state.spawns.filter { $0.value.at >= day }
        state.delegateTasks = state.delegateTasks.filter { state.attempts[$0.value] != nil }
        state.files = state.files.filter { $0.value.mtime >= week }
        state.metaRuns = state.metaRuns.filter { state.sessions[$0] != nil }
        state.pendingCalls = state.pendingCalls.filter { $0.value.at >= week }
        changed = true
    }

    /// Drops a `[hr:…]` tag from a label.
    static func untagged(_ label: String) -> String {
        guard let ref = TaskRef.firstTag(in: label) else { return label }
        let t = label.replacingOccurrences(of: ref.tag, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? label : t
    }
}

/// The remote's host and credentials never enter task metadata.
enum TaskGit {
    static func slug(_ remote: String) -> String? {
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        let path: String
        if remote.contains("://") {
            guard let url = URLComponents(string: remote), let scheme = url.scheme?.lowercased(),
                  ["http", "https", "ssh"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
            path = url.path
        } else {
            guard let colon = remote.firstIndex(of: ":") else { return nil }
            let host = remote[..<colon]
            guard let at = host.firstIndex(of: "@"), at != host.startIndex, host.index(after: at) != host.endIndex,
                  !host.contains("/"), !host.contains(where: \.isWhitespace) else { return nil }
            path = String(remote[remote.index(after: colon)...])
        }
        let parts = path.split(separator: "/").suffix(2)
        guard parts.count == 2, let owner = parts.first, var name = parts.last else { return nil }
        if name.hasSuffix(".git") { name = name.dropLast(4) }
        guard !name.isEmpty, owner != ".", owner != "..", name != ".", name != ".." else { return nil }
        return TaskText.clean("\(owner)/\(name)", limit: 400)
    }

    static func repository(at cwd: String) -> String? {
        guard cwd.hasPrefix("/") else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        var dir = URL(fileURLWithPath: cwd, isDirectory: true).resolvingSymlinksInPath()
        while true {
            // A versioned home folder (dotfiles) isn't the project a session works in.
            if dir.path == home || dir.path == "/" { return nil }
            let git = dir.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return remote(in: git) }
                guard let pointer = read(git, max: 8192), pointer.hasPrefix("gitdir:") else { return nil }
                let path = pointer.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !path.isEmpty else { return nil }
                return remote(in: URL(fileURLWithPath: path, isDirectory: true, relativeTo: dir).standardizedFileURL)
            }
            dir.deleteLastPathComponent()
        }
    }

    private static func remote(in git: URL) -> String? {
        var common = git
        let commonFile = git.appendingPathComponent("commondir")
        if FileManager.default.fileExists(atPath: commonFile.path) {
            guard let path = read(commonFile, max: 8192)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty else { return nil }
            common = URL(fileURLWithPath: path, isDirectory: true, relativeTo: git).standardizedFileURL
        }
        guard let config = read(common.appendingPathComponent("config"), max: 256 * 1024) else { return nil }
        var remote: Substring?
        var first: String?
        for line in config.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                remote = nil
                if let quote = line.firstIndex(of: "\""), let end = line[line.index(after: quote)...].firstIndex(of: "\""),
                   line[line.index(after: line.startIndex)..<quote].trimmingCharacters(in: .whitespaces).lowercased() == "remote" {
                    remote = line[line.index(after: quote)..<end]
                }
            } else if let remote, let equal = line.firstIndex(of: "="),
                      line[..<equal].trimmingCharacters(in: .whitespaces).lowercased() == "url" {
                let value = line[line.index(after: equal)...].trimmingCharacters(in: .whitespaces)
                let url: String
                if value.hasPrefix("\""), let quote = value.dropFirst().firstIndex(of: "\"") {
                    url = String(value[value.index(after: value.startIndex)..<quote])
                } else {
                    let comment = value.firstIndex { $0 == "#" || $0 == ";" } ?? value.endIndex
                    url = String(value[..<comment])
                }
                if remote == "origin" { return slug(url) }
                if first == nil { first = url }
            }
        }
        return first.flatMap(slug)
    }

    private static func read(_ url: URL, max: Int) -> String? {
        guard let bytes = try? openRegularFile(url.path)?.file.read(upToCount: max + 1), bytes.count <= max else { return nil }
        return String(data: bytes, encoding: .utf8)
    }
}

private func openRegularFile(_ path: String) -> (file: FileHandle, stat: stat)? {
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
        close(fd)
        return nil
    }
    return (FileHandle(fileDescriptor: fd, closeOnDealloc: true), st)
}
