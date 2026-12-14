import Foundation
import HeadroomKit

extension JSONScan {
    func contains(_ span: ByteSpan, _ needle: StaticString) -> Bool {
        p.find(needle, from: span.start, to: span.end) != nil
    }

    /// The first well-formed `[hr:RUN:PATH]` in a value's raw bytes. Tags are plain ASCII, so the
    /// (possibly huge, escaped) prompt around them is never decoded.
    func firstTag(_ span: ByteSpan) -> TaskRef? {
        var pos = span.start
        while let at = p.find("[hr:", from: pos, to: span.end) {
            pos = at + 4
            let limit = min(span.end, pos + TaskRunID.maxLength + TaskPath.maxLength + 2)
            if let end = p.find(0x5D, from: pos, to: limit), let ref = TaskRef(p.text(pos, end)) { return ref }
        }
        return nil
    }

    /// Bytes between `open` and `close` inside `span`, for the harness's own XML-ish notices.
    func between(_ span: ByteSpan, _ open: StaticString, _ close: StaticString, limit: Int = 400) -> String? {
        guard let at = p.find(open, from: span.start, to: span.end) else { return nil }
        let start = at + open.utf8CodeUnitCount
        return p.find(close, from: start, to: start + min(span.end - start, limit)).map { p.text(start, $0) }
    }
}

/// Matches a T3 Code delegate to the session it started without storing the brief: the start of
/// the brief, whitespace collapsed, hashed. T3 Code puts a sentence of its own in front ("Act as
/// the … sub-agent for this task."), so a child's first message is hashed from every word start
/// near its beginning.
public enum Fingerprint {
    /// Bytes of the normalized brief that are compared.
    static let length = 160
    /// Briefs shorter than this never bind: too likely to repeat.
    static let minimum = 24
    /// How far into the child's first message the brief may start.
    static let reach = 320

    static func normalized(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(min(text.utf8.count, reach + length + 8))
        var space = false
        for b in text.utf8 {
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 {
                space = !out.isEmpty
                continue
            }
            if space { out.append(0x20); space = false }
            out.append(b)
            if out.count >= reach + length { break }
        }
        return out
    }

    /// The delegate's side; nil for a brief too short to tell apart.
    static func brief(_ task: String) -> UInt64? {
        let n = normalized(task)
        return n.count >= minimum ? Bytes.hash(n.prefix(length)) : nil
    }

    /// The child's side: one hash per word start within `reach`.
    static func candidates(_ firstMessage: String) -> [UInt64] {
        let n = normalized(firstMessage)
        guard n.count >= minimum else { return [] }
        return (0..<min(n.count, reach)).filter { $0 == 0 || n[$0 - 1] == 0x20 }.map { Bytes.hash(n[$0..<min($0 + length, n.count)]) }
    }
}

// MARK: - Claude Code

/// What the task observer needs from one Claude Code transcript line. Everything else (tool
/// inputs and outputs, what anyone typed) is skipped unread or read and dropped.
enum ClaudeTranscript {
    enum Tool: String, Codable, Sendable { case agent, delegate, workflow, taskStatus }

    struct Spawn {
        var id: String
        var tool: Tool
        var title: String?
        var agentType: String?
        var model: String?
        var provider: String?
        var tag: TaskRef?
        var brief: UInt64?
        var statusTaskID: String?
    }

    struct Result {
        var toolUseID: String
        var isError: Bool
        /// The text of the result, only for tools whose result is JSON we read.
        var text: String?
    }

    /// `toolUseResult` fields.
    struct ResultMeta {
        var agentID: String?
        var status: String?
        var model: String?
        var runID: String?
        var workflowName: String?
        /// `TaskCreate`: the new item's id (`task.id`).
        var taskID: String?
    }

    struct Line {
        var assistant = false
        var at: Double?
        var cwd: String?
        var branch: String?
        /// Which app wrote it: `cli`, `claude-desktop`, `sdk-ts`, …
        var entrypoint: String?
        /// A tool result or progress line read only for its time (`lineTime`, and only when no
        /// later line of the batch says more): the session is still at work.
        var activityOnly = false
        /// "[Request interrupted by user]" (or "… for tool use"): the person stopped the turn.
        var interrupted = false
        /// The harness's usage-limit message ("You've hit your session limit · resets 3pm").
        var limit: String?
        /// Questions to a person and plan-list changes.
        var calls: [HarnessCall] = []
        var messageKey: String?
        var model: String?
        var tokens: Int64 = 0
        var endTurn = false
        /// A workflow agent handing back its result: its last act.
        var returnsOutput = false
        var spawns: [Spawn] = []
        var results: [Result] = []
        var resultMeta: ResultMeta?
        /// `<task-notification>`: a background agent or workflow ended.
        var notice: (toolUseID: String, status: String)?
        /// T3 Code: "Delegated task ID (title) [status]:", or nil status for "asked a question".
        var delegateNotice: (taskID: String, status: String?)?
        /// The first message's text, only when asked for (to match a delegate).
        var text: String?
    }

    /// The string values that follow `needle` (`"key":"`) in a line, read off the bytes: each one's
    /// start and end. A value longer than `limit` is passed as nil; `body` returns false to stop.
    static func values(after needle: StaticString, _ p: UnsafePointer<UInt8>, _ n: Int, limit: Int, _ body: (ByteSpan?) -> Bool) {
        var pos = 0
        while let hit = p.find(needle, from: pos, to: n) {
            pos = hit + needle.utf8CodeUnitCount
            let end = p.find(0x22, from: pos, to: pos + min(n - pos, limit))
            guard body(end.map { ByteSpan(start: pos, end: $0) }) else { return }
            pos = end ?? pos
        }
    }

    /// Every `"tool_use_id":"…"` value in a line.
    static func resultIDs(_ p: UnsafePointer<UInt8>, _ n: Int) -> [String] {
        var out: [String] = []
        values(after: "\"tool_use_id\":\"", p, n, limit: 200) { id in
            if let id { out.append(p.text(id.start, id.end)) }
            return id != nil
        }
        return out
    }

    static func tool(_ name: JSONScan.Name) -> Tool? {
        switch name {
        case "Agent", "Task": .agent
        case "mcp__t3-code__delegate_task": .delegate
        case "Workflow": .workflow
        case "mcp__t3-code__task_status": .taskStatus
        default: nil
        }
    }

    static let interruptText: StaticString = "[Request interrupted by user"

    /// Whether a string value starts with Claude Code's interrupt marker.
    static func isInterrupt(_ s: JSONScan, _ v: ByteSpan) -> Bool {
        guard let raw = s.rawString(v), raw.count >= interruptText.utf8CodeUnitCount else { return false }
        return memcmp(raw.baseAddress!, interruptText.utf8Start, interruptText.utf8CodeUnitCount) == 0
    }

    /// A line's time: the first `"timestamp":"…"`. Claude Code writes it right after `message`,
    /// whose strings can't hold an unescaped match.
    static func lineTime(_ p: UnsafePointer<UInt8>, _ n: Int) -> Double? {
        var time: Double?
        values(after: "\"timestamp\":\"", p, n, limit: 40) { v in
            time = v.flatMap { FastTimestamp.parse(UnsafeBufferPointer(start: p + $0.start, count: $0.count)) }
            return false
        }
        return time
    }

    /// Also used on user lines skipped by the activity parser, such as untracked tool results.
    static func runMetadata(_ p: UnsafePointer<UInt8>, _ n: Int) -> (ai: String?, custom: String?, branch: String?)? {
        let head = min(n, 220)
        guard Bytes.contains(p, head, "\"type\":\"ai-title\"") || Bytes.contains(p, head, "\"type\":\"custom-title\"")
            || Bytes.contains(p, head, "\"aiTitle\"") || Bytes.contains(p, head, "\"customTitle\"")
            // Every line carries the branch after its message: a short one says it as well as a
            // multi-megabyte tool result, without scanning the result byte by byte.
            || (n <= 64 * 1024 && Bytes.contains(p, n, "\"gitBranch\"")) else { return nil }
        let s = JSONScan(p, n)
        var type: ByteSpan?, ai: String?, custom: String?, branch: String?
        guard s.members({ key, v in
            switch key {
            case "type": type = v
            case "aiTitle" where v.count <= 8192: ai = TaskText.title(s.string(v))
            case "customTitle" where v.count <= 8192: custom = TaskText.title(s.string(v))
            case "gitBranch" where v.count <= 8192: branch = TaskText.clean(s.string(v), limit: 400)
            default: break
            }
        }), let type else { return nil }
        if let ai, s.string(type, is: "ai-title") { return (ai, nil, nil) }
        if let custom, s.string(type, is: "custom-title") { return (nil, custom, nil) }
        if let branch, s.string(type, is: "user") || s.string(type, is: "assistant") { return (nil, nil, branch) }
        return nil
    }

    /// Which tool calls an assistant line makes, from its `"name":"…"` keys: one pass over the bytes.
    static func toolNames(_ p: UnsafePointer<UInt8>, _ n: Int) -> (spawning: Bool, calling: Bool) {
        var spawning = false, calling = false
        values(after: "\"name\":\"", p, n, limit: 80) { v in
            guard let v else { return true }
            let name = JSONScan.Name(start: p + v.start, count: v.count)
            if tool(name) != nil || "StructuredOutput" ~= name { spawning = true } else if HarnessCall.isWatched(name) { calling = true }
            return true
        }
        return (spawning, calling)
    }

    /// `wanted` says whether a tool result belongs to a spawn or call being tracked and whether
    /// its text is needed; `wantText` asks for the text of a first user message.
    static func parse(_ p: UnsafePointer<UInt8>, _ n: Int, wanted: (String) -> (tracked: Bool, text: Bool), wantText: Bool, readBranch: Bool) -> Line? {
        let assistant = Bytes.contains(p, n, "\"type\":\"assistant\"")
        var interruptHint = false
        if !assistant {
            guard Bytes.contains(p, n, "\"type\":\"user\"") else {
                // Older Claude Code wrote a foreground agent's and a long command's progress as
                // lines of their own; the type sits near the start.
                return Bytes.contains(p, min(n, 600), "\"type\":\"progress\"") ? Line(activityOnly: true) : nil
            }
            let notice = Bytes.contains(p, n, "task-notification") || Bytes.contains(p, n, "\"content\":\"Delegated task ")
            // The marker is a short line of its own; tool output is never looked into for it.
            interruptHint = n < 16_384 && Bytes.contains(p, n, interruptText)
            // Tool results (often megabytes of output) are walked only when one is for a tracked
            // spawn or call; any other result only says the session is still at work.
            let ids = resultIDs(p, n)
            guard wantText || notice || interruptHint || ids.contains(where: { wanted($0).tracked }) else {
                return ids.isEmpty ? nil : Line(activityOnly: true)
            }
        }
        let (spawning, calling) = assistant ? toolNames(p, n) : (false, false)
        // The harness's own error lines are small.
        let limitHint = assistant && n < 16_384 && (Bytes.contains(p, n, "\"isApiErrorMessage\":true") || Bytes.contains(p, n, "\"error\":\"rate_limit\"")
            || (Bytes.contains(p, n, "\"model\":\"<synthetic>\"") && Bytes.contains(p, n, "limit")))
        let s = JSONScan(p, n)
        var line = Line()
        var type: ByteSpan?, message: ByteSpan?, resultSpan: ByteSpan?
        var requestID: String?
        var isMeta = false, apiError = false, rateLimited = false
        guard s.members({ key, v in
            switch key {
            case "type": type = v
            case "message": message = v
            case "timestamp": line.at = s.time(v)
            case "cwd": line.cwd = s.string(v)
            case "gitBranch" where readBranch && v.count <= 8192: line.branch = TaskText.clean(s.string(v), limit: 400)
            case "entrypoint": line.entrypoint = s.string(v)
            case "requestId": requestID = s.string(v)
            case "toolUseResult": resultSpan = v
            case "isMeta": isMeta = s.bool(v) == true
            case "isApiErrorMessage": apiError = s.bool(v) == true
            case "error": rateLimited = s.string(v, is: "rate_limit")
            default: break
            }
        }), let type, let message else { return nil }
        line.assistant = s.string(type, is: "assistant")
        if !line.assistant, !s.string(type, is: "user") { return s.string(type, is: "progress") ? Line(activityOnly: true) : nil }

        var content: ByteSpan?, usage: ByteSpan?
        var messageID: String?
        s.members(message) { key, v in
            switch key {
            case "content": content = v
            case "id": messageID = s.string(v)
            case "model": line.model = s.string(v)
            case "usage": usage = v
            case "stop_reason": line.endTurn = s.string(v, is: "end_turn")
            default: break
            }
        }
        if line.assistant {
            if let messageID { line.messageKey = requestID.map { messageID + ":" + $0 } ?? messageID }
            if let usage, let u = ClaudeLogParser.parseUsage(s, usage) { line.tokens = u.tokens.fresh }
            if spawning || calling, let content { spawns(s, content, into: &line) }
            if limitHint, let content, let text = firstText(s, content) {
                let lower = text.lowercased()
                if rateLimited || (apiError || line.model == "<synthetic>") && lower.contains("limit")
                    && (lower.contains("limit reached") || lower.contains("hit your")) {
                    line.limit = HarnessText.limitNote(text)
                }
            }
            return line
        }
        guard let content else { return line }
        if s.isString(content) {
            // A plain message: a notice from the harness, or what someone typed.
            if interruptHint, isInterrupt(s, content) {
                line.interrupted = true
            } else if s.contains(content, "<task-notification>"), let id = s.between(content, "<tool-use-id>", "</tool-use-id>"),
               let status = s.between(content, "<status>", "</status>") {
                line.notice = (id, status)
            } else if let raw = s.rawString(content), raw.count > 15, memcmp(raw.baseAddress!, "Delegated task ", 15) == 0 {
                line.delegateNotice = delegateNotice(raw)
            } else if wantText, !isMeta {
                line.text = s.string(content)
            }
            return line
        }
        s.forEachElement(content.start) { el in
            var kind: ByteSpan?, body: ByteSpan?, text: ByteSpan?
            var id: String?
            var isError = false
            s.members(el) { key, v in
                switch key {
                case "type": kind = v
                case "tool_use_id": id = s.string(v)
                case "is_error": isError = s.bool(v) == true
                case "content": body = v
                case "text": text = v
                default: break
                }
            }
            guard let kind else { return true }
            if s.string(kind, is: "tool_result"), let id {
                let w = wanted(id)
                if w.tracked { line.results.append(Result(toolUseID: id, isError: isError, text: w.text ? body.flatMap { resultText(s, $0) } : nil)) }
            } else if s.string(kind, is: "text"), let text {
                if interruptHint, isInterrupt(s, text) { line.interrupted = true }
                else if wantText, !isMeta, line.text == nil { line.text = s.string(text) }
            }
            return true
        }
        if !line.results.isEmpty, let resultSpan, s.isObject(resultSpan) {
            var m = ResultMeta()
            s.members(resultSpan) { key, v in
                switch key {
                case "agentId": m.agentID = s.string(v)
                case "status": m.status = s.string(v)
                case "resolvedModel": m.model = s.string(v)
                case "runId": m.runID = s.string(v)
                case "workflowName": m.workflowName = s.string(v)
                case "task" where s.isObject(v):
                    s.forEachMember(v.start) { k, id in
                        if s.key(k, is: "id") { m.taskID = s.string(id) ?? s.int(id).map(String.init) }
                        return m.taskID == nil
                    }
                default: break
                }
            }
            line.resultMeta = m
        }
        return line
    }

    /// The first text block of an assistant message's content.
    static func firstText(_ s: JSONScan, _ content: ByteSpan) -> String? {
        var out: String?
        s.forEachElement(content.start) { el in
            var kind: ByteSpan?, text: ByteSpan?
            s.members(el) { key, v in
                switch key {
                case "type": kind = v
                case "text": text = v
                default: break
                }
            }
            if let kind, s.string(kind, is: "text"), let text { out = s.string(text) }
            return out == nil
        }
        return out
    }

    static func spawns(_ s: JSONScan, _ content: ByteSpan, into line: inout Line) {
        s.forEachElement(content.start) { el in
            var kind: ByteSpan?, input: ByteSpan?
            var id: String?, tool: Tool?, name: String?
            var returns = false
            s.members(el) { key, v in
                switch key {
                case "type": kind = v
                case "id": id = s.string(v)
                case "input": input = v
                case "name":
                    guard let raw = s.rawString(v).map({ JSONScan.Name($0) }) else { break }
                    tool = Self.tool(raw)
                    returns = "StructuredOutput" ~= raw
                    if tool == nil, HarnessCall.isWatched(raw) { name = s.string(v) }
                default: break
                }
            }
            guard let kind, s.string(kind, is: "tool_use") else { return true }
            if returns { line.returnsOutput = true }
            if let name, let id {
                // The few harness tools read for questions and plans: small inputs, decoded whole.
                let object = input.flatMap { span in
                    try? JSONSerialization.jsonObject(with: Data(UnsafeBufferPointer(start: s.p + span.start, count: span.count)))
                } as? [String: Any]
                if let call = HarnessCall.read(name: name, id: id, input: object ?? [:]) { line.calls.append(call) }
                return true
            }
            guard let id, let tool, let input else { return true }
            var sp = Spawn(id: id, tool: tool)
            // Where a tag may be: the label first, then the prompt.
            var tags: [ByteSpan] = []
            s.members(input) { key, v in
                switch (tool, key) {
                case (.agent, "description"), (.delegate, "title"):
                    sp.title = s.string(v)
                    tags.insert(v, at: 0)
                case (.agent, "subagent_type"), (.delegate, "role"): sp.agentType = s.string(v)
                case (.agent, "model"): sp.model = s.string(v)
                case (.agent, "prompt"): tags.append(v)
                case (.delegate, "task"):
                    tags.append(v)
                    sp.brief = s.string(v).flatMap(Fingerprint.brief)
                case (.delegate, "target"):
                    s.members(v) { key, v in
                        switch key {
                        case "model": sp.model = s.string(v)
                        case "providerInstanceId": sp.provider = providerName(s.string(v))
                        default: break
                        }
                    }
                case (.taskStatus, "taskId"): sp.statusTaskID = s.string(v)
                default: break
                }
            }
            sp.tag = tags.lazy.compactMap { s.firstTag($0) }.first
            line.spawns.append(sp)
            return true
        }
    }

    /// The text of a tool result: a string, or the first text block.
    static func resultText(_ s: JSONScan, _ body: ByteSpan) -> String? {
        if s.isString(body) { return s.string(body) }
        var out: String?
        s.forEachElement(body.start) { el in
            s.forEachMember(el.start) { k, v in
                if s.key(k, is: "text") { out = s.string(v) }
                return out == nil
            }
            return out == nil
        }
        return out
    }

    /// "Delegated task ID (title) [status]:" on the first line, or "Delegated task ID asked a question …".
    static func delegateNotice(_ raw: UnsafeBufferPointer<UInt8>) -> (String, String?)? {
        let bytes = Array(raw.prefix(2000))
        var end = bytes.count
        // The first line ends at an escaped newline.
        for i in 0..<max(0, bytes.count - 1) where bytes[i] == 0x5C && bytes[i + 1] == 0x6E { end = i; break }
        let first = bytes[15..<end]
        guard let space = first.firstIndex(of: 0x20) else { return nil }
        let id = String(decoding: first[first.startIndex..<space], as: UTF8.self)
        let rest = String(decoding: first[space...], as: UTF8.self)
        if rest.hasPrefix(" asked a question") { return (id, nil) }
        guard let close = rest.range(of: "]:", options: .backwards), let open = rest[..<close.lowerBound].lastIndex(of: "[") else { return nil }
        return (id, String(rest[rest.index(after: open)..<close.lowerBound]))
    }

    /// Only the harness family, never the instance id (which can name the account).
    static func providerName(_ instance: String?) -> String? {
        guard let i = instance?.lowercased() else { return nil }
        if i.contains("codex") || i.contains("openai") { return "codex" }
        if i.contains("claude") || i.contains("anthropic") { return "claude" }
        return nil
    }
}

// MARK: - Questions and plans

/// A harness tool call read for what it says to a person or about the session's plan. Only these
/// inputs are decoded, and only the question, its answers and the plan's titles are kept.
enum HarnessCall: Equatable {
    /// A question waiting on a person. `async`: Codex's `request_user_input_async`, whose output
    /// comes back at once; the person's next message answers it.
    case ask(id: String, text: String, options: [String], async: Bool)
    /// The whole list: titles and statuses in order, with the harness's ids when it has them.
    case planList(tool: String, items: [PlanDraft])
    /// Claude Code `TaskCreate`: one new item, whose id comes back in the result.
    case planCreate(id: String, title: String)
    /// Claude Code `TaskUpdate`.
    case planUpdate(taskID: String, status: String?, title: String?)
    /// The Claude desktop app's plan tool without `items`: steps by position, 1-based.
    case planStep(advance: Bool, done: [Int], start: Int?)
    /// The desktop app's turn wrap-up, which checks off the list.
    case planFinish

    struct PlanDraft: Equatable {
        var id: String?
        var title: String
        var status: String?
    }

    static let watched: [StaticString] = ["AskUserQuestion", "ExitPlanMode", "TodoWrite", "TaskCreate", "TaskUpdate",
                                          "mcp__ccd_turn__update_plan", "mcp__ccd_turn__wrap_up"]

    static func isWatched(_ name: JSONScan.Name) -> Bool { watched.contains { $0 ~= name } }

    /// Plan tool names as `plan.mirror` gives them.
    static func toolLabel(_ name: String) -> String {
        switch name {
        case "TodoWrite": "todo"
        case "TaskCreate", "TaskUpdate": "tasks"
        case "update_plan": "codex-plan"
        default: "desktop-plan"
        }
    }

    static func read(name: String, id: String, input: [String: Any]) -> HarnessCall? {
        func string(_ value: Any?) -> String? { (value as? String) ?? (value as? Int).map(String.init) }
        func int(_ value: Any?) -> Int? { (value as? Int) ?? (value as? String).flatMap { Int($0) } }
        /// The whole list under `key`, each item titled by its `title` field.
        func list(_ key: String, _ title: String, ids: Bool = false) -> HarnessCall? {
            (input[key] as? [[String: Any]]).map { items in
                .planList(tool: toolLabel(name), items: items.compactMap { item in
                    (item[title] as? String).map { PlanDraft(id: ids ? string(item["id"]) : nil, title: $0, status: item["status"] as? String) }
                })
            }
        }
        switch name {
        case "AskUserQuestion", "request_user_input", "request_user_input_async":
            return HarnessText.question(input).map { .ask(id: id, text: $0.text, options: $0.options, async: name.hasSuffix("_async")) }
        case "ExitPlanMode":
            let first = (input["plan"] as? String).flatMap(HarnessText.firstLine)
            return .ask(id: id, text: HarnessText.clip("Approve the plan?" + (first.map { " " + $0 } ?? ""), TaskQuestion.maxLength),
                        options: ["Approve", "Keep planning"], async: false)
        case "TodoWrite":
            return list("todos", "content", ids: true)
        case "update_plan":
            return list("plan", "step")
        case "TaskCreate":
            return (input["subject"] as? String).map { .planCreate(id: id, title: $0) }
        case "TaskUpdate":
            return string(input["taskId"]).map { .planUpdate(taskID: $0, status: input["status"] as? String, title: input["subject"] as? String) }
        case "mcp__ccd_turn__update_plan":
            if let whole = list("items", "content") { return whole }
            let done = (input["done"] as? [Any])?.compactMap(int) ?? []
            let start = int(input["start"])
            let advance = input["advance"] as? Bool ?? false
            return advance || !done.isEmpty || start != nil ? .planStep(advance: advance, done: done, start: start) : nil
        case "mcp__ccd_turn__wrap_up":
            return .planFinish
        default:
            return nil
        }
    }
}

/// Trimming for what the observer writes from harness tool inputs.
enum HarnessText {
    static let optionLimit = 6
    static let optionLength = 60
    static let titleLength = 120
    static let noteLength = 120

    /// Whitespace collapsed, cut to `limit` characters with an ellipsis.
    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > limit else { return flat }
        return String(flat.prefix(max(0, limit - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The first line with text, without Markdown heading or list marks.
    static func firstLine(_ text: String) -> String? {
        for raw in text.split(whereSeparator: \.isNewline) {
            let t = raw.drop { $0 == "#" || $0 == "*" || $0 == "-" || $0 == ">" || $0.isWhitespace }
            if !t.isEmpty { return clip(String(t), titleLength) }
        }
        return nil
    }

    /// The first question of `questions` (Claude Code `question`, Codex `question` or `title`),
    /// with "(+N more)" when there are others, and its answers' labels.
    static func question(_ input: [String: Any]) -> (text: String, options: [String])? {
        guard let qs = input["questions"] as? [[String: Any]], let first = qs.first,
              let raw = (first["question"] as? String) ?? (first["title"] as? String) ?? (first["header"] as? String),
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let more = qs.count > 1 ? " (+\(qs.count - 1) more)" : ""
        let text = clip(raw, TaskQuestion.maxLength - more.count) + more
        let labels = (first["options"] as? [Any] ?? []).compactMap { o -> String? in
            let l = (o as? String) ?? (o as? [String: Any])?["label"] as? String
            return l.map { clip($0, optionLength) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        return (text, Array(labels.prefix(optionLimit)))
    }

    /// The harness's limit message, without the reset epoch older Claude Code appended ("…|1760000000").
    static func limitNote(_ text: String) -> String {
        var t = Substring(text)
        if let bar = t.lastIndex(of: "|"), t[t.index(after: bar)...].allSatisfy(\.isNumber) { t = t[..<bar] }
        let note = clip(String(t), noteLength)
        return note.isEmpty ? "Usage limit reached" : note
    }

    /// A stable id for an item the harness gives none: its position and a hash of its title.
    static func positionalID(_ index: Int, _ title: String) -> String {
        "\(index + 1)-" + String(Bytes.hash(title.utf8), radix: 16).prefix(6)
    }
}

// MARK: - Codex

/// What the task observer needs from one Codex rollout line.
enum CodexTranscript {
    enum Event {
        case meta(id: String, cwd: String?, at: Double?, repo: String?, branch: String?)
        case model(String)
        case started
        /// The turn ended; `limited` when it ended on a usage limit.
        case completed(limited: Bool)
        /// `turn_aborted`; `interrupted` when the person stopped it.
        case aborted(interrupted: Bool)
        /// Running total; `limited` when the rate-limit snapshot says a limit was reached.
        case tokens(Int64, limited: Bool)
        case text(String)
        /// Any other line of a turn: a tool call, its output, reasoning.
        case activity
        /// A user message other than the first (answers an async question).
        case userMessage
        /// `update_plan` or `request_user_input`.
        case call(HarnessCall)
        /// The output of a call the observer waits on.
        case output(callID: String)
        /// An error event saying a usage limit was hit.
        case limit
    }

    /// A line's time, when it is one of the first two keys (Codex writes it first): read without
    /// walking the payload.
    static func activity(_ p: UnsafePointer<UInt8>, _ n: Int) -> Double? {
        let s = JSONScan(p, n)
        var at: Double?
        var seen = 0
        s.forEachMember(0) { k, v in
            if s.key(k, is: "timestamp") { at = s.time(v) }
            seen += 1
            return at == nil && seen < 2
        }
        return at
    }

    static func parse(_ p: UnsafePointer<UInt8>, _ n: Int, wantText: Bool, pendingCall: String? = nil) -> (at: Double?, event: Event)? {
        /// Whether the line's first `reach` bytes (nil: all of it) hold `needle`.
        func has(_ needle: StaticString, within reach: Int? = 220) -> Bool { Bytes.contains(p, min(n, reach ?? n), needle) }
        enum Kind { case meta, context, event, item, call, output, activity }
        let kind: Kind
        if has("\"type\":\"event_msg\"") {
            let read = has("\"type\":\"token_count\"") || has("\"type\":\"task_started\"") || has("\"type\":\"task_complete\"")
                || has("\"type\":\"turn_aborted\"") || (has("\"type\":\"error\"") && has("usage_limit", within: nil))
            kind = read ? .event : .activity
        } else if has("\"type\":\"session_meta\"") {
            kind = .meta
        } else if has("\"type\":\"turn_context\"") {
            kind = .context
        } else if has("\"type\":\"response_item\"") {
            if has("\"role\":\"user\"", within: 400) {
                let typed = has("\"user.text\"", within: nil)
                if wantText, typed { kind = .item } else {
                    // Codex's own context messages ride as user messages too; only typed ones answer.
                    return activity(p, n).map { ($0, typed || !has("content_item_kinds", within: nil) ? .userMessage : .activity) }
                }
            } else if has("\"name\":\"update_plan\"", within: 600) || has("\"name\":\"request_user_input", within: 600) {
                // A call's name sits in the first few hundred bytes.
                kind = .call
            } else if let id = pendingCall, has("_output\"", within: 400), memmem(p, min(n, 800), id, id.utf8.count) != nil {
                kind = .output
            } else {
                kind = .activity
            }
        } else {
            return nil
        }
        if kind == .activity { return activity(p, n).map { ($0, .activity) } }
        let s = JSONScan(p, n)
        var at: Double?
        var payload: ByteSpan?
        s.members { key, v in
            switch key {
            case "timestamp": at = s.time(v)
            case "payload": payload = v
            default: break
            }
        }
        guard let payload else { return nil }
        // What each kind reads of the payload.
        var type: ByteSpan?, info: ByteSpan?, reason: ByteSpan?
        var name: String?, callID: String?, arguments: String?, id: String?, cwd: String?, model: String?, repo: String?, branch: String?, text: String?
        var started: Double?
        s.members(payload) { key, v in
            switch (kind, key) {
            case (.call, "type"), (.event, "type"): type = v
            case (.call, "name"): name = s.string(v)
            case (.call, "call_id"): callID = s.string(v)
            case (.output, "call_id"): callID = callID ?? s.string(v)
            case (.call, "arguments"): arguments = s.string(v)
            case (.meta, "id"): id = s.string(v)
            case (.meta, "cwd"): cwd = s.string(v)
            case (.meta, "timestamp"): started = s.time(v)
            case (.meta, "git"):
                s.members(v) { key, v in
                    switch key {
                    case "branch" where v.count <= 8192: branch = TaskText.clean(s.string(v), limit: 400)
                    case "repository_url" where v.count <= 8192: repo = s.string(v).map(TaskGit.slug) ?? repo
                    default: break
                    }
                }
            case (.context, "model"): model = s.string(v)
            case (.event, "info"): info = s.isNull(v) ? nil : v
            case (.event, "reason"): reason = v
            case (.item, "content"):
                s.forEachElement(v.start) { el in
                    s.forEachMember(el.start) { k, v in
                        if s.key(k, is: "text") { text = s.string(v) }
                        return text == nil
                    }
                    return text == nil
                }
            default: break
            }
        }
        switch kind {
        case .activity:
            return (at, .activity)
        case .call:
            guard let type, s.string(type, is: "function_call"), let name, let callID else { return (at, .activity) }
            let input = arguments.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
            return (at, HarnessCall.read(name: name, id: callID, input: input ?? [:]).map { .call($0) } ?? .activity)
        case .output:
            return (at, callID.map { .output(callID: $0) } ?? .activity)
        case .meta:
            return id.map { (at, .meta(id: $0, cwd: cwd, at: started ?? at, repo: repo, branch: branch)) }
        case .context:
            return model.map { (at, .model($0)) }
        case .event:
            guard let type else { return nil }
            if s.string(type, is: "task_started") { return (at, .started) }
            // A turn that failed on a usage limit says so in its error (`usage_limit_exceeded`).
            if s.string(type, is: "task_complete") { return (at, .completed(limited: has("usage_limit", within: nil))) }
            if s.string(type, is: "turn_aborted") { return (at, .aborted(interrupted: reason.map { s.string($0, is: "interrupted") } ?? false)) }
            if s.string(type, is: "error") { return (at, .limit) }
            // `rate_limits.rate_limit_reached_type` is null until a limit is hit.
            let limited = has("\"rate_limit_reached_type\":\"", within: nil)
            var total: [Int64]?
            if let info {
                s.members(info) { key, v in
                    if "total_token_usage" ~= key { total = CodexLogParser.codexTotals(s, v) }
                }
            } else if !limited {
                return (at, .activity)
            }
            // input − cached + output: the tokens that weren't cache reads. Wrapping: the totals are
            // whatever the line holds, and a damaged number must not trap.
            return total.map { (at, .tokens(max(0, $0[0] &- $0[1]) &+ $0[2], limited: limited)) } ?? (limited ? (at, .limit) : nil)
        case .item:
            return text.map { (at, .text($0)) }
        }
    }
}
