import Foundation
import HeadroomKit

/// `headroom mcp`: a stdio Model Context Protocol server. Newline-delimited JSON-RPC 2.0 on
/// standard input and output (`initialize`, `notifications/initialized`, `ping`, `tools/list`,
/// `tools/call`). Tools read the allowance and the task runs, and declare and update tasks with
/// the same operations, checks and answers as `headroom task`.
struct MCPServer {
    var ctx: TaskContext
    var snapshotURL: URL

    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    func serve() -> Int32 {
        while let line = ctx.input.readLine() {
            if let reply = handle(line) { ctx.output(reply) }
        }
        return .ok
    }

    /// The reply to one line, or nil for notifications and blank lines.
    func handle(_ line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
            return error(nil, -32700, "parse error")
        }
        // JSON, but not a request object (a batch, say, which MCP doesn't have).
        guard let msg = json as? [String: Any] else { return error(nil, -32600, "invalid request") }
        let id = msg["id"]
        guard let method = msg["method"] as? String else {
            return id == nil ? nil : error(id, -32600, "invalid request")
        }
        let params = msg["params"] as? [String: Any] ?? [:]
        // Notifications get no reply, known or not.
        guard let id, !(id is NSNull) else { return nil }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String
            return result(id, [
                "protocolVersion": asked.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[1],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "headroom", "version": HeadroomCLI.version],
                "instructions": "Headroom shows the user how much Claude, Codex, and Gemini allowance is left and what long agent runs are doing. "
                    + "For work with 3 or more steps, read task_guide once, declare a plan with plan_tasks, put each task's tag in the description of the agent you spawn for it, "
                    + "and report with update_task. task_status shows your run after a context compaction.",
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": Self.tools.map(\.listing)])
        case "tools/call":
            guard let name = params["name"] as? String, Self.tools.contains(where: { $0.name == name }) else { return error(id, -32602, "unknown tool") }
            let (text, failed) = call(name, params["arguments"] as? [String: Any] ?? [:])
            return result(id, ["content": [["type": "text", "text": text]], "isError": failed])
        default:
            return error(id, -32601, "method not found: \(method)")
        }
    }

    // MARK: Tools

    /// What a tool answers, and whether that is what's wrong with the call.
    func call(_ name: String, _ args: [String: Any]) -> (String, Bool) {
        guard let tool = Self.tools.first(where: { $0.name == name }) else { return ("unknown tool", true) }
        do { return (try tool.call(self, args), false) } catch { return (error.message, true) }
    }

    struct Tool {
        var name: String
        var description: String
        /// The argument it can't do without. A tool that has one changes tasks; the rest only read.
        var required: String?
        var properties: [String: Any] = [:]
        var call: (MCPServer, [String: Any]) throws(Failure) -> String

        /// Its entry in `tools/list`.
        var listing: [String: Any] {
            var schema: [String: Any] = ["type": "object", "properties": properties], entry: [String: Any] = ["name": name, "description": description]
            if let required { schema["required"] = [required] } else { entry["annotations"] = ["readOnlyHint": true] }
            entry["inputSchema"] = schema
            return entry
        }
    }

    static func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    static func flag(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }

    static let runDescription = "Run id. Omit it to use $HEADROOM_RUN, else the session this server was started in, resolved on every call "
        + "(following `headroom task adopt`). After /clear or a resume that session can be stale: pass the run id explicitly (task_status shows it)."

    static var taskProperties: [String: Any] { [
        "id": text("Path id such as api/tests; may start with RUN: (from a [hr:RUN:PATH] tag)"),
        "title": text("Up to 120 characters"),
        "effort": ["type": ["string", "number"], "description": "xs, s, m, l, xl (1, 2, 4, 8, 16) or a positive number; relative to siblings"],
        "importance": ["type": "string", "enum": ["critical", "normal", "optional"]],
        "steps": ["type": "integer", "minimum": 1, "description": "Total steps"],
    ] }

    static var tools: [Tool] { [
        Tool(name: "get_headroom", description: "Weekly Claude, Codex, and Gemini allowance left, time to renewal, the 5-hour session and blocks, from Headroom.app's snapshot.") { server, _ throws(Failure) in
            guard let s = SnapshotFile.read(from: server.snapshotURL) else { throw Failure("Headroom has not written a snapshot yet. Is the app running?") }
            return HeadroomCLI.jsonOutput(s, now: server.ctx.now())
        },
        Tool(name: "get_tasks", description: "Task runs as a tree with states, progress (done, in flight, estimate), must-haves, ETA and tokens. For your own run, task_status is shorter.",
             properties: ["run": text("Only this run"), "all": flag("Every run from the last 7 days, not just active ones")]) { server, args in
            server.ctx.json(server.ctx.runs(only: (args["run"] as? String).flatMap(TaskRunID.sanitize), all: args["all"] as? Bool == true).runs)
        },
        Tool(name: "task_status", description: "Your run as a compact tree: one line per task with its id, state, steps, and age or note. Use it to find your place after a context compaction.",
             properties: ["run": text(runDescription), "titles": flag("Add each task's title")]) { server, args throws(Failure) in
            let run = try server.ctx.requiredRun(args["run"] as? String)
            return TaskEcho.status(run, titles: args["titles"] as? Bool == true, ctx: server.ctx)?.joined(separator: "\n")
                ?? "run \(run): nothing reported yet. For work with 3 or more steps, declare a plan (task_guide explains how)."
        },
        Tool(name: "task_guide", description: "How to report progress: whether to plan, how to tag delegated agents, and what each outcome means. Read it once before long multi-step work.",
             properties: ["run": text(runDescription)]) { server, args in TaskCommand.guide(run: server.ctx.run(args["run"] as? String)) },
        Tool(name: "plan_tasks", description: "Declare the run's tasks at once. Returns each task's tag, [hr:RUN:PATH], to put in the description of the agent spawned for it. Ids must be unique.",
             required: "tasks", properties: [
                 "run": text(runDescription),
                 "title": text("Title for the run"),
                 "project": text("The project's folder name"),
                 "tasks": ["type": "array", "description": "Tasks; each may have children (ids relative to the parent)",
                           "items": ["type": "object", "required": ["id"], "properties": taskProperties.merging(["children": ["type": "array", "items": ["type": "object"]]]) { a, _ in a }]],
             ], call: planTasks),
        Tool(name: "update_task", description: "Add, start, report progress on, wait on, or close tasks. start, done, fail, skip and cancel take several ids. "
                 + "Returns the run's percent and what is still open. Once a plan exists only add creates tasks; a task with open children closes only with force.",
             required: "action", properties: taskProperties.merging([
                 "action": ["type": "string", "enum": TaskOps.actions],
                 "ids": ["type": "array", "items": ["type": "string"], "description": "Several ids at once, instead of id"],
                 "run": text(runDescription),
                 "step": ["type": ["integer", "string"], "description": "progress: steps done, K/N"],
                 "fraction": ["type": "number", "minimum": 0, "maximum": 1, "description": "progress: how far, 0 to 1"],
                 "note": text("progress, wait: up to 400 characters"),
                 "for": ["type": "string", "enum": ["input", "dependency", "limit"], "description": "wait: what it waits for"],
                 "options": ["type": "array", "items": ["type": "string"], "description": "wait: answers the user can pick"],
                 "evidence": text("done: what shows it is done"),
                 "reason": text("fail (required), skip, cancel: why"),
                 "instead": text("fail: the task taking over (another way to the same end); the run isn't failed while it holds"),
                 "force": flag("done, fail, skip, cancel: also close open tasks under it the same way"),
             ]) { a, _ in a }, call: updateTask),
    ] }

    private static func planTasks(_ server: MCPServer, _ args: [String: Any]) throws(Failure) -> String {
        let run = try server.ctx.requiredRun(args["run"] as? String)
        var plan = try TaskOps.plan(["tasks": args["tasks"] ?? []])
        guard !plan.tasks.isEmpty else { throw Failure("No tasks given.") }
        (plan.title, plan.project) = (TaskText.title(args["title"] as? String), TaskText.title(args["project"] as? String))
        do {
            return try TaskOps.declare(plan, run: run, heading: "Declared \(plan.tasks.count) tasks in run \(run):", ctx: server.ctx).joined(separator: "\n")
        } catch { throw Failure(error.message.prefix(1).uppercased() + error.message.dropFirst()) }
    }

    /// One of `Verb.all`, with the command line's options, checks and answers.
    private static func updateTask(_ server: MCPServer, _ args: [String: Any]) throws(Failure) -> String {
        guard let verb = (args["action"] as? String).flatMap(Verb.named) else {
            throw Failure("update_task needs action: one of \(TaskOps.actions.joined(separator: ", "))")
        }
        // An empty `ids` beside an `id` (callers fill unused lists with []) means the `id`.
        let listed = (args["ids"] as? [Any])?.compactMap(TaskOps.string) ?? [], ids = listed.isEmpty ? [TaskOps.string(args["id"])].compactMap(\.self) : listed
        guard !ids.isEmpty else { throw Failure("update_task needs id (or ids)") }
        // Nothing silently dropped: an option the verb doesn't take is a mistake.
        let takes = verb.options.map { $0 == "option" ? "options" : $0 }
        let known = ["title", "effort", "importance", "steps", "step", "fraction", "note", "for", "evidence", "reason", "force", "options", "instead"]
        if let stray = known.first(where: { !takes.contains($0) && args[$0] != nil && !(args[$0] is NSNull) }) {
            throw Failure("\(verb.name) doesn't use \(stray); \(verb.name) takes \(takes.isEmpty ? "no options" : takes.joined(separator: ", ")) (and run)")
        }
        var q = TaskOps.Request(action: verb.name, ids: ids, force: args["force"] as? Bool == true, run: args["run"] as? String)
        for k in takes where k != "force" && k != "options" { q.options[k] = TaskOps.string(args[k]) }
        q.answers = (args["options"] as? [Any])?.compactMap(TaskOps.string) ?? []
        return try TaskOps.apply(q, ctx: server.ctx).tagged.joined(separator: "\n")
    }

    // MARK: JSON-RPC

    func result(_ id: Any, _ value: Any) -> String? { encode(["jsonrpc": "2.0", "id": id, "result": value]) }
    func error(_ id: Any?, _ code: Int, _ message: String) -> String? { encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]]) }

    func encode(_ obj: [String: Any]) -> String? { jsonText(obj) }
}
