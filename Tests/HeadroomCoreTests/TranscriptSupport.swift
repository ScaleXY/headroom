import Foundation
import HeadroomKit
import Testing
@testable import HeadroomCore

/// Synthetic transcript pieces in the shapes Claude Code 2.1, the Claude desktop app and Codex 0.167 write.
enum Fx {
    /// Two hours ago, on the minute: transcripts' times sit just before their files' real mtimes.
    static let t0 = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 7200)
    static let cwd = "/Users/someone/code/demo"
    static func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    static func ts(_ s: Double) -> String { ISO8601DateFormatter.headroomMillis.string(from: at(s)) }

    static func json(_ o: Any) -> String {
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]
        return String(decoding: try! JSONSerialization.data(withJSONObject: o, options: options), as: UTF8.self)
    }

    static func line(_ o: [String: Any]) -> String { json(o) + "\n" }

    // MARK: Claude content blocks

    static func text(_ t: String) -> [String: Any] { ["type": "text", "text": t] }

    static func toolUse(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    static func agentCall(_ id: String, _ description: String, prompt: String = "p") -> [String: Any] {
        toolUse(id, "Agent", ["description": description, "prompt": prompt, "subagent_type": "general-purpose"])
    }

    static func delegateCall(_ id: String, _ title: String, task: String, provider: String = "codex_someone_direct") -> [String: Any] {
        let target = ["model": "gpt-6.1", "providerInstanceId": provider]
        return toolUse(id, "mcp__t3-code__delegate_task", ["title": title, "task": task, "role": "implementation", "mode": "full", "target": target])
    }

    static func ask(_ id: String, _ questions: KeyValuePairs<String, [String]>) -> [String: Any] {
        toolUse(id, "AskUserQuestion", ["questions": questions.map { q, options in
            ["question": q, "header": "Pick", "multiSelect": false, "options": options.map { ["label": $0, "description": "about " + $0] }] as [String: Any]
        }])
    }

    static func todos(_ id: String, _ items: KeyValuePairs<String, String>) -> [String: Any] {
        toolUse(id, "TodoWrite", ["todos": items.map { ["content": $0, "status": $1, "activeForm": "Doing " + $0] }])
    }

    /// What T3 Code prepends to a delegate's brief in the child's first message.
    static func delegated(_ brief: String) -> String { "Act as the implementation sub-agent for this task.\n\n" + brief }

    // MARK: Codex lines, keys in the order Codex writes them (the parser looks for the type near the start)

    static func codex(_ s: Double, _ type: String, _ payload: String) -> String {
        #"{"timestamp":"\#(ts(s))","ordinal":1,"type":"\#(type)","payload":{\#(payload)}}"# + "\n"
    }

    static func codexMeta(_ s: Double, _ id: String) -> String {
        codex(s, "session_meta", #""session_id":"\#(id)","id":"\#(id)","timestamp":"\#(ts(s))","cwd":"\#(cwd)","originator":"T3 Code","model_provider":"openai""#)
    }

    static func codexEvent(_ s: Double, _ type: String, _ extra: String = "") -> String {
        codex(s, "event_msg", #""type":"\#(type)"\#(extra)"#)
    }

    static func codexTokens(_ s: Double, input: Int, cached: Int, output: Int) -> String {
        codexEvent(s, "token_count", #","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output),"total_tokens":\#(input + output)}}"#)
    }

    static func codexUser(_ s: Double, _ text: String, kind: String = "user.text") -> String {
        let kinds = #""internal_chat_message_metadata_passthrough":{"content_item_kinds":["\#(kind)"]}"#
        return codex(s, "response_item", #""type":"message","role":"user","content":[{"type":"input_text","text":\#(json(text))}],\#(kinds)"#)
    }

    static func codexCall(_ s: Double, _ name: String, _ callID: String, _ arguments: [String: Any]) -> String {
        codex(s, "response_item", #""type":"function_call","name":"\#(name)","arguments":\#(json(json(arguments))),"call_id":"\#(callID)""#)
    }

    static func codexOutput(_ s: Double, _ callID: String, _ output: String) -> String {
        codex(s, "response_item", #""type":"function_call_output","call_id":"\#(callID)","output":\#(json(output))"#)
    }

    /// A session that began a turn: its meta at 0, the turn at 1 and, unless nil, what the user typed at 1.1.
    static func codexStart(_ id: String, user: String? = "go") -> [String] {
        [codexMeta(0, id), codexEvent(1, "task_started")] + (user.map { [codexUser(1.1, $0)] } ?? [])
    }
}

/// A log under an `ObserverHome`'s transcript home, written a batch of lines at a time.
class LogFile {
    let home: ObserverHome
    let relative: String
    var path: String { home.logs.path(relative) }

    init(_ home: ObserverHome, _ relative: String) {
        self.home = home
        self.relative = relative
    }

    func write(_ lines: [String]) throws { try home.logs.write(relative, lines.joined()) }

    /// Appends and, given an observer, has it read the file.
    @discardableResult func append(_ lines: [String], ingest observer: TaskObserver? = nil) async throws -> TaskObserver.Report {
        try home.logs.append(relative, lines.joined())
        return await observer?.ingest(paths: [path]) ?? .init()
    }
}

/// One Claude transcript and the lines that go in it: a session's own, or one of its agents'.
final class Transcript: LogFile {
    let session: String
    let agent: String?
    private let stem: String

    init(_ home: ObserverHome, session: String, agent: String? = nil, folder: String = "subagents") {
        (self.session, self.agent) = (session, agent)
        stem = ".claude/projects/p/" + (agent.map { "\(session)/\(folder)/agent-\($0)" } ?? session)
        super.init(home, stem + ".jsonl")
    }

    func agent(_ id: String, folder: String = "subagents") -> Transcript { Transcript(home, session: session, agent: id, folder: folder) }

    /// What the observer wrote for the session's run, and the run that folds to.
    var events: [TaskEvent] { home.events(session) }
    var run: TaskRun? { home.fold(session) }

    private func line(_ type: String, _ s: Double, _ message: [String: Any], _ extra: [String: Any?]) -> String {
        var o: [String: Any] = ["type": type, "timestamp": Fx.ts(s), "sessionId": session, "cwd": Fx.cwd, "uuid": UUID().uuidString, "message": message]
        if let agent { o.merge(["agentId": agent, "isSidechain": true]) { $1 } }
        return Fx.line(o.merging(extra.compactMapValues { $0 }) { $1 })
    }

    func assistant(_ s: Double, _ id: String, tokens: Int = 0, stop: String = "tool_use", _ content: [[String: Any]], extra: [String: Any] = [:]) -> String {
        let usage = ["input_tokens": tokens, "output_tokens": tokens, "cache_read_input_tokens": 50_000, "cache_creation_input_tokens": 0]
        let message: [String: Any] = ["id": id, "role": "assistant", "model": "claude-opus-5-5", "stop_reason": stop, "content": content, "usage": usage]
        return line("assistant", s, message, extra.merging(["requestId": "req-" + id]) { old, _ in old })
    }

    /// An assistant message that is only text.
    func says(_ s: Double, _ id: String, _ text: String = "…", tokens: Int = 0, stop: String = "tool_use") -> String {
        assistant(s, id, tokens: tokens, stop: stop, [Fx.text(text)])
    }

    func user(_ s: Double, _ content: Any, result: [String: Any]? = nil, origin: [String: Any]? = nil) -> String {
        line("user", s, ["role": "user", "content": content], ["toolUseResult": result, "origin": origin])
    }

    /// A tool call's result: text, or content blocks.
    func result(_ s: Double, _ call: String, _ content: Any, error: Bool = false, _ result: [String: Any]? = nil) -> String {
        user(s, [["type": "tool_result", "tool_use_id": call, "content": content, "is_error": error]], result: result)
    }

    /// A background agent called and, half a second later, launched: what makes a session a run.
    func launch(_ s: Double, _ call: String, _ agent: String, _ description: String = "Helper", prompt: String = "p", tokens: Int = 0) -> String {
        assistant(s, "launch-" + call, tokens: tokens, [Fx.agentCall(call, description, prompt: prompt)])
            + result(s + 0.5, call, "launched", ["status": "async_launched", "agentId": agent])
    }

    func notification(_ s: Double, call: String, status: String) -> String {
        user(s, "<task-notification>\n<task-id>b1</task-id>\n<tool-use-id>\(call)</tool-use-id>\n<status>\(status)</status>\n<summary>Agent \"x\" finished</summary>\n</task-notification>",
             origin: ["kind": "task-notification", "producer": "session-task"])
    }

    /// Writes the agent's `.meta.json`, as Claude Code does when it starts one.
    func writeMeta(_ description: String, call: String? = nil, finished: Bool? = nil, type: String = "general-purpose") throws {
        let o: [String: Any?] = ["agentType": type, "description": description, "spawnDepth": 1, "requestShape": "background",
                                 "toolUseId": call, "finished": finished]
        try home.logs.write(stem + ".meta.json", Fx.json(o.compactMapValues { $0 }))
    }
}

/// A transcript home plus a Headroom home, and observers over them with a settable clock.
final class ObserverHome: @unchecked Sendable {
    let logs: TempHome
    let home: URL
    final class Clock: @unchecked Sendable { var now = Fx.at(3600) }
    let clock = Clock()

    init() throws {
        logs = try TempHome()
        home = logs.url.appendingPathComponent("headroom", isDirectory: true)
    }

    func observer() -> TaskObserver {
        let clock = self.clock
        return TaskObserver(roots: logs.roots, home: home, now: { clock.now })
    }

    /// A new observer that has scanned the home once.
    @discardableResult func scanned(since: Date = Fx.t0) async -> TaskObserver {
        let o = observer()
        _ = await o.scan(since: since)
        return o
    }

    func session(_ id: String) -> Transcript { Transcript(self, session: id) }
    func codex(_ name: String) -> LogFile { LogFile(self, ".codex/sessions/2026/10/10/rollout-\(name).jsonl") }

    /// A run somebody declared a task in, so its session is observed whatever it does.
    func declare(_ run: String, _ task: String = "work") throws {
        try TaskJournal.append([TaskEvent(at: Fx.t0, run: run, source: .agent, op: .add(.init(id: task)))], stream: .journal, home: home)
    }

    func events(_ run: String) -> [TaskEvent] { TaskJournal.read(run: run, home: home) }
    func runs() -> [String] { TaskJournal.runs(home: home) }
    func fold(_ run: String) -> TaskRun? { TaskFold.fold(events(run), now: clock.now).first }

    /// Every byte written under the Headroom home's task directory.
    func allBytes() -> String {
        let dir = TaskJournal.directory(.observed, home: home)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.map { (try? String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)) ?? "" }.joined()
    }
}

extension TaskRun {
    func node(_ id: String) -> TaskNode { nodes.first { $0.id == id }! }
}

extension Array where Element == TaskEvent {
    func ops(_ name: String) -> [TaskEvent] { filter { $0.op.name == name } }
    func attempt(_ key: String) -> TaskEvent.AttemptSpec? {
        lazy.compactMap { if case .attempt(let a) = $0.op, a.key == key { a } else { nil } }.last
    }
    func end(_ key: String) -> TaskAttemptOutcome? {
        lazy.compactMap { if case .attemptEnd(let k, let o) = $0.op, k == key { o } else { nil } }.last
    }
    /// The activity written for a session or attempt, oldest first.
    func activity(_ key: String) -> [(at: Date, tokens: Int64?)] {
        compactMap { if case .activity(key, _, let tokens) = $0.op { ($0.at, tokens) } else { nil } }
    }
    func tokens(_ key: String) -> Int64? { activity(key).compactMap(\.tokens).last }

    var waits: [(task: String?, attempt: String?, reason: TaskWaitReason, note: String?, options: [String]?, at: Date)] {
        compactMap { if case .wait(let t, let a, let r, let n, let o) = $0.op { (t, a, r, n, o, $0.at) } else { nil } }
    }
    var mirrors: [(items: [TaskPlanItem], tool: String?)] {
        compactMap { if case .planMirror(let items, let tool) = $0.op { (items, tool) } else { nil } }
    }
    var metas: [(project: String?, harness: String?, host: String?, cwd: String?)] {
        compactMap { if case .meta(_, let p, let h, let host, let cwd, _, _, _, _) = $0.op { (p, h, host, cwd) } else { nil } }
    }
}
