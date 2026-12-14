import Foundation
import HeadroomKit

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
        let words = text.utf8.split(maxSplits: reach + length) { $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }
        return Array(words.joined(separator: CollectionOfOne(0x20)).prefix(reach + length))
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

// MARK: - Claude Code

/// Only what a line says about the session, its agents, questions and plan is read. Everything else
/// (tool inputs and outputs, what anyone typed) is skipped unread or read and dropped.
extension TaskObserver {
    /// How much a line had to say: all that was read, only that the session is still at work, or nothing.
    enum LineUse { case skipped, read, activity }

    private static let spawners: [String: SpawnRec.Tool] = [
        "Agent": .agent, "Task": .agent, "Workflow": .workflow,
        "mcp__t3-code__delegate_task": .delegate, "mcp__t3-code__task_status": .taskStatus,
    ]

    /// What a main session's line says about its run; lines skipped for activity, such as untracked
    /// tool results, say it too.
    func claudeMetadata(_ line: JSONValue, session: String) {
        // Every line carries the branch after its message: a short one says it as well as a
        // multi-megabyte tool result, without scanning the result byte by byte.
        guard line.prefix(220).contains("itle\"") || line.count <= 64 * 1024 && line.contains("\"gitBranch\"") else { return }
        let fields = line.object
        func set(_ field: WritableKeyPath<SessionRec, String?>, _ value: String?) {
            guard fields.isWhole, let value else { return }
            state.sessions[session]?[keyPath: field] = value
            touch("session:" + session)
        }
        switch fields["type"] {
        case "ai-title": set(\.sessionTitle, fields["aiTitle"].label(TaskText.titleLimit))
        case "custom-title": set(\.customTitle, fields["customTitle"].label(TaskText.titleLimit))
        case "user", "assistant": set(\.branch, fields["gitBranch"].label(400))
        default: break
        }
    }

    func claudeLine(_ line: JSONValue, _ file: inout TranscriptFile) -> LineUse {
        let use = readClaude(line, &file)
        if use != .read, file.role == .session, let session = file.session { claudeMetadata(line, session: session) }
        return use
    }

    private func readClaude(_ line: JSONValue, _ file: inout TranscriptFile) -> LineUse {
        let wantText = file.role == .session && !file.sawText
        // The harness's own lines are small; tool output is never looked into for them.
        let short = line.count < 16_384
        if !line.contains("\"type\":\"assistant\"") {
            guard line.contains("\"type\":\"user\"") else {
                // Older Claude Code wrote a foreground agent's and a long command's progress as
                // lines of their own; the type sits near the start.
                return line.prefix(600).contains("\"type\":\"progress\"") ? .activity : .skipped
            }
            // Tool results (often megabytes of output) are walked only when one is for a tracked
            // spawn or call; any other result only says the session is still at work.
            if !wantText, !line.contains("task-notification"), !line.contains("\"content\":\"Delegated task "),
               !(short && line.contains(Self.interruption)) {
                let results = line.strings(after: "\"tool_use_id\":\"", limit: 200).compactMap(\.string)
                if !results.contains(where: { state.spawns[$0] != nil || state.calls?[$0] != nil }) { return results.isEmpty ? .skipped : .activity }
            }
        }
        let fields = line.object
        guard fields.isWhole, let session = file.session, let owner = file.owner, fields["message"].exists else { return .skipped }
        let message = fields["message"].object, at = fields["timestamp"].time ?? 0
        switch fields["type"] {
        case "assistant": claudeReply(fields, message, short: short, &file, owner: owner, session: session, at: at)
        case "user": claudeInput(fields, message, short: short, wantText: wantText, &file, owner: owner, session: session, at: at)
        case "progress": return .activity
        default: return .skipped
        }
        return .read
    }

    private static let interruption: StaticString = "[Request interrupted by user"

    /// Work in a transcript at `at`, and what the line says about its session.
    func claudeWork(_ file: TranscriptFile, _ fields: JSONObject = JSONObject(), at: Double, works: Bool, reply: Bool = false) {
        if let agent = file.agent {
            if works, var a = state.attempts[agent] {
                if a.out.run == nil { a.startedAt = min(a.startedAt, at) }
                a.worked(at: at)
                state.attempts[agent] = a
                if !reply { foregroundWork(agent, at: at) }
            }
            touch(agent)
        } else if let session = file.session, var s = state.sessions[session] {
            // After its turn ended, only a reply of its own counts as activity.
            if works, reply || s.stoppedAt == nil {
                s.startedAt = s.lastAt == 0 ? at : min(s.startedAt, at)
                s.worked(at: at)
            }
            if s.project == nil || s.cwd == nil, let cwd = fields["cwd"].string {
                s.project = s.project ?? Bytes.lastPathComponent(cwd)
                s.cwd = s.cwd ?? (cwd.isEmpty ? nil : cwd)
            }
            s.branch = fields["gitBranch"].label(400) ?? s.branch
            if s.host == nil, fields["entrypoint"] == "claude-desktop" { s.host = Self.desktopHost }
            state.sessions[session] = s
            touch("session:" + session)
        }
    }

    /// An assistant line: a reply, whose tool calls may spawn agents, ask a person or change the plan.
    private func claudeReply(_ fields: JSONObject, _ message: JSONObject, short: Bool, _ file: inout TranscriptFile,
                             owner: String, session: String, at: Double) {
        file.sawText = true
        let model = message["model"].string, key = ClaudeLogParser.key(fields, message)
        // Each message's usage once.
        var tokens = ClaudeLogParser.usage(message)?.tokens.fresh ?? 0
        if let hash = key.map({ Bytes.hash($0.utf8) }) {
            if file.recentKeys.contains(hash) { tokens = 0 } else { file.recentKeys = Array((file.recentKeys + [hash]).suffix(8)) }
        }
        let limit = short ? Self.limitNote(fields, message, model: model) : nil
        // The harness's limit message is no work: it must not clear the wait it raises.
        let works = at > 0 && limit == nil
        let calls = message["content"].elements.map(\.object).filter { $0["type"] == "tool_use" }
        let ends = message["stop_reason"] == "end_turn"

        claudeWork(file, fields, at: at, works: works, reply: true)
        state[owner]?.tokens += tokens
        if let agent = file.agent, var a = state.attempts[agent] {
            a.model = a.model ?? model
            // A subagent's turn ends once, with its answer; a workflow agent hands its result back.
            if ends || calls.contains(where: { $0["name"] == "StructuredOutput" }), at > a.endedAt ?? 0 { (a.endedAt, a.outcome) = (at, .ok) }
            state.attempts[agent] = a
            if works { foregroundWork(agent, at: at) }
        } else if file.agent == nil, var s = state.sessions[session] {
            if let model, limit == nil, model != "<synthetic>" { s.model = model }
            if works, s.stoppedAt != nil, key != s.stopKey { (s.stoppedAt, s.stopKey, s.interrupted) = (nil, nil, nil) }
            if ends, at > 0 { (s.stoppedAt, s.stopKey) = (at, key) }
            state.sessions[session] = s
        }
        if let limit { state[owner]?.limited(at: at, note: limit) }

        for call in calls {
            guard let id = call["id"].string, let name = call["name"].string else { continue }
            if let tool = Self.spawners[name] {
                if call["input"].exists { spawned(tool, id: id, call["input"].object, by: owner, session: session, at: at) }
            } else if Self.harnessTools.contains(name) {
                harnessCall(name, id: id, call["input"].decoded as? [String: Any] ?? [:], owner: owner, session: session, at: at)
            }
        }
    }

    /// The harness's usage-limit message ("You've hit your session limit · resets 3pm"), when the line is one.
    private static func limitNote(_ fields: JSONObject, _ message: JSONObject, model: String?) -> String? {
        let limited = fields["error"] == "rate_limit"
        guard limited || fields["isApiErrorMessage"].bool == true || model == "<synthetic>", let text = message["content"].firstText else { return nil }
        let lower = text.lowercased()
        return limited || lower.contains("limit reached") || lower.contains("limit") && lower.contains("hit your") ? HarnessText.limitNote(text) : nil
    }

    /// A user line: tool results, a notice from the harness, or what someone typed.
    private func claudeInput(_ fields: JSONObject, _ message: JSONObject, short: Bool, wantText: Bool, _ file: inout TranscriptFile,
                             owner: String, session: String, at: Double) {
        let content = message["content"], blocks = content.elements.map(\.object)
        // "[Request interrupted by user]" (or "… for tool use"): the person stopped the turn.
        let interrupted = short && (content.startsWith(Self.interruption)
            || blocks.contains { $0["type"] == "text" && $0["text"].startsWith(Self.interruption) })
        claudeWork(file, fields, at: at, works: at > 0)

        for block in blocks where block["type"] == "tool_result" {
            guard let id = block["tool_use_id"].string else { continue }
            let failed = block["is_error"].bool == true
            if let call = state.pendingCalls[id] { answered(id, call, failed: failed, fields["toolUseResult"].object, at: at) }
            else if let spawn = state.spawns[id] {
                result(of: id, spawn, block["content"], fields["toolUseResult"].object, at: at, failure: failed ? interrupted ? .interrupted : .error : nil)
            }
        }
        if interrupted {
            if at > 0 { interrupt(owner, session: session, at: at) }
        } else if content.isString, content.contains("<task-notification>"),
                  let id = content.between("<tool-use-id>", "</tool-use-id>"), let status = content.between("<status>", "</status>") {
            // A background agent or workflow ended.
            end(spawn: id, at: at, status == "completed" ? .ok : .error)
        } else if content.startsWith("Delegated task ") {
            delegateNotice(content.rawText(limit: 2000), at: at)
        } else if wantText, fields["isMeta"].bool != true, let text = content.firstText {
            file.sawText = true
            firstMessage(text, session)
        }
    }

    /// The first message typed into a session: kept as hashes while it might be a delegate's brief.
    private func firstMessage(_ text: String, _ session: String) {
        let candidates = Fingerprint.candidates(text)
        if !candidates.isEmpty, state.sessions[session]?.boundTo == nil { state.sessions[session]?.candidates = candidates }
    }

    /// T3 Code: "Delegated task ID (title) [status]:" on the first line, or "Delegated task ID asked a question …".
    private func delegateNotice(_ text: String, at: Double) {
        let line = text.components(separatedBy: "\\n")[0].dropFirst(15)
        guard let space = line.firstIndex(of: " "), let key = state.delegateTasks[String(line[..<space])] else { return }
        if line[space...].hasPrefix(" asked a question") {
            state.attempts[key]?.waitAt = at
            touch(key)
        } else if let close = line.range(of: "]:", options: .backwards), let open = line[space..<close.lowerBound].lastIndex(of: "[") {
            end(key, at: at, line[open..<close.lowerBound] == "[completed" ? .ok : .error)
        }
    }

    // MARK: Spawns and their results

    private func spawned(_ tool: SpawnRec.Tool, id: String, _ input: JSONObject, by owner: String, session: String, at: Double) {
        guard state.spawns[id] == nil else { return }
        var spawn = SpawnRec(tool: tool, spawner: owner, session: session, at: at)
        /// Where a tag may be: the label first, then the prompt.
        func label(_ label: JSONValue, prompt: JSONValue) {
            spawn.title = label.string.map(Self.untagged)
            spawn.tag = (label.firstTag ?? prompt.firstTag)?.description
        }
        switch tool {
        case .agent:
            label(input["description"], prompt: input["prompt"])
            (spawn.agentType, spawn.model) = (input["subagent_type"].string, input["model"].string)
        case .delegate:
            let key = "delegate:" + id, target = input["target"].object
            label(input["title"], prompt: input["task"])
            (spawn.agentType, spawn.model, spawn.attempt) = (input["role"].string, target["model"].string, key)
            state.attempts[key] = AttemptRec(key: key, kind: .delegate, session: session, spawner: owner, toolUseID: id, tag: spawn.tag, title: spawn.title,
                                             agentType: spawn.agentType, model: spawn.model, provider: Self.harness(target["providerInstanceId"].string),
                                             startedAt: at, lastAt: at, brief: input["task"].string.flatMap(Fingerprint.brief))
            touch(key)
        case .taskStatus: spawn.statusTaskID = input["taskId"].string
        case .workflow: break
        }
        state.spawns[id] = spawn
        // An agent whose meta named this call was read first.
        if tool == .agent, let a = state.attempts.values.first(where: { $0.toolUseID == id && $0.kind == .agent }) { link(a.key, to: id) }
    }

    /// Only the harness family, never the instance id (which can name the account).
    private static func harness(_ instance: String?) -> String? {
        guard let i = instance?.lowercased() else { return nil }
        return i.contains("codex") || i.contains("openai") ? "codex" : i.contains("claude") || i.contains("anthropic") ? "claude" : nil
    }

    private func result(of id: String, _ spawn: SpawnRec, _ content: JSONValue, _ meta: JSONObject, at: Double, failure: TaskAttemptOutcome?) {
        state.spawns[id]?.resultAt = spawn.resultAt ?? at
        func attempt(_ key: String, _ kind: TaskAttemptKind) -> AttemptRec {
            AttemptRec(key: key, kind: kind, session: spawn.session, spawner: spawn.spawner, provider: "claude", startedAt: spawn.at, lastAt: spawn.at)
        }
        switch spawn.tool {
        case .agent:
            guard let key = meta["agentId"].string.flatMap(TaskRunID.sanitize).map({ "agent:" + $0 }) else {
                // No agent id: it failed or was cut short, maybe after its meta file linked it.
                if let failure { end(spawn: id, at: at, failure) }
                return
            }
            if state.attempts[key] == nil { state.attempts[key] = attempt(key, .agent) }
            link(key, to: id)
            if let model = meta["resolvedModel"].string { state.attempts[key]?.model = model }
            if let outcome = failure ?? (meta["status"] == "completed" ? .ok : nil) { end(key, at: at, outcome) }
            touch(key)
        case .workflow:
            guard let run = meta["runId"].string, let key = TaskRunID.sanitize(run).map({ "workflow:" + $0 }) else { return }
            if state.attempts[key] == nil {
                var a = attempt(key, .workflow)
                (a.toolUseID, a.title, a.agentType) = (id, meta["workflowName"].string, "workflow")
                a.workflowFile = state.sessions[spawn.session]?.dir.map { $0 + "/workflows/" + run + ".json" }
                state.attempts[key] = a
            }
            state.spawns[id]?.attempt = key
            if let ended = spawn.endedAt { end(key, at: ended, spawn.outcome ?? .ok) }
            if failure != nil { end(key, at: at, .error) }
            touch(key)
        case .delegate:
            guard let key = spawn.attempt else { return }
            let json = content.firstText.flatMap { jsonObject(Data($0.utf8)) }
            if let task = json?["taskId"] as? String { state.delegateTasks[task] = key }
            // A waited call returns the outcome itself; no later message to the parent follows it.
            if let outcome = failure != nil ? .error : Self.outcome(json) { end(key, at: at, outcome) }
            touch(key)
        case .taskStatus:
            guard let key = spawn.statusTaskID.flatMap({ state.delegateTasks[$0] }) else { return }
            if let outcome = Self.outcome(content.firstText.flatMap { jsonObject(Data($0.utf8)) }) { end(key, at: at, outcome) }
        }
    }

    /// How a T3 Code task ended, from its `status`; nil while it runs.
    private static func outcome(_ task: [String: Any]?) -> TaskAttemptOutcome? {
        switch task?["status"] as? String {
        case "completed": .ok
        case "failed", "interrupted", "cancelled", "canceled": .error
        default: nil
        }
    }

    /// The person interrupted a turn: the session stops, and the foreground agents it was
    /// waiting on are cut off with it. In an agent's own transcript, that agent is.
    private func interrupt(_ owner: String, session: String, at: Double) {
        guard owner.hasPrefix("session:") else { return end(owner, at: at, .interrupted) }
        for (id, spawn) in state.spawns where spawn.tool == .agent && spawn.spawner == owner && spawn.resultAt == nil && spawn.endedAt == nil && spawn.at <= at {
            end(spawn: id, at: at, .interrupted)
        }
        if var s = state.sessions[session], s.stoppedAt == nil {
            (s.stoppedAt, s.stopKey, s.interrupted) = (at, nil, true)
            state.sessions[session] = s
            touch(owner)
        }
    }

    // MARK: Questions and plans

    /// The Claude Code tools read for what they say to a person or about the session's plan. Only
    /// these inputs are decoded, and only the question, its answers and the plan's titles are kept.
    private static let harnessTools: Set<String> = ["AskUserQuestion", "ExitPlanMode", "TodoWrite", "TaskCreate", "TaskUpdate",
                                                    "mcp__ccd_turn__update_plan", "mcp__ccd_turn__wrap_up"]

    /// A question to a person or a change to the plan. Plans count only from the main session's own transcript.
    private func harnessCall(_ name: String, id: String, _ input: [String: Any], owner: String, session: String, at: Double) {
        func ask(_ text: String, _ options: [String]) {
            state[owner]?.question = PendingQuestion(id: id, text: text, options: options, at: at)
            // The output of Codex's `request_user_input_async` comes back at once; the person's next message answers it.
            state.pendingCalls[id] = CallRec(kind: name.hasSuffix("_async") ? .asyncQuestion : .question, owner: owner, session: session, at: at)
            touch(owner)
        }
        switch name {
        case "AskUserQuestion", "request_user_input", "request_user_input_async":
            if let question = HarnessText.question(input) { ask(question.text, question.options) }
        case "ExitPlanMode":
            let plan = (input["plan"] as? String).flatMap(HarnessText.firstLine)
            ask(HarnessText.clip("Approve the plan?" + (plan.map { " " + $0 } ?? ""), TaskQuestion.maxLength), ["Approve", "Keep planning"])
        case _ where !owner.hasPrefix("session:"):
            break
        case "TaskCreate":
            // Its id comes back in the result.
            if let title = input["subject"] as? String {
                state.pendingCalls[id] = CallRec(kind: .planCreate, owner: owner, session: session, at: at, title: title)
            }
        default:
            state.sessions[session]?.replan(name, input, at: at)
            touch(owner)
        }
    }

    /// The result of a question or plan call.
    private func answered(_ id: String, _ call: CallRec, failed: Bool = false, _ meta: JSONObject = JSONObject(), at: Double) {
        state.pendingCalls[id] = nil
        if call.kind == .planCreate {
            guard !failed else { return }
            let item = meta["task"].object["id"]
            state.sessions[call.session]?.planned(call.title ?? "", id: item.string ?? item.int.map(String.init), at: at)
            touch("session:" + call.session)
        } else if state[call.owner]?.question?.id == id {
            state[call.owner]?.question?.answeredAt = at
            touch(call.owner)
        }
    }

    // MARK: - Codex

    /// A rollout's `session_meta`: which session it is, and where it runs.
    func codexMetadata(_ line: JSONValue, _ file: inout TranscriptFile) {
        let fields = line.object, payload = fields["payload"].object
        guard let id = payload["id"].string, TaskRunID.sanitize(id) == id else { return }
        file.session = id
        let cwd = payload["cwd"].string, git = payload["git"].object, remote = git["repository_url"]
        let at = payload["timestamp"].time ?? fields["timestamp"].time ?? 0
        var s = state.sessions[id] ?? SessionRec(id: id, harness: "codex", project: cwd.flatMap(Bytes.lastPathComponent), startedAt: at, lastAt: at)
        s.cwd = s.cwd ?? cwd.flatMap { $0.isEmpty ? nil : $0 }
        s.repo = (remote.count <= 8192 ? remote.string : nil).flatMap(TaskGit.slug) ?? s.repo
        s.branch = git["branch"].label(400) ?? s.branch
        state.sessions[id] = s
        touch("session:" + id)
    }

    func codexLine(_ line: JSONValue, _ file: inout TranscriptFile) {
        /// Whether the line's first bytes hold `needle`: what a line is, and a call's name, sit there.
        func starts(with needle: StaticString, within reach: Int = 220) -> Bool { line.prefix(reach).contains(needle) }
        let isEvent = starts(with: "\"type\":\"event_msg\"")
        if !isEvent, starts(with: "\"type\":\"session_meta\"") { return codexMetadata(line, &file) }
        let isContext = !isEvent && starts(with: "\"type\":\"turn_context\""), isItem = !isEvent && !isContext
        guard let session = file.session, let question = state.sessions[session].map({ $0.question }),
              !isItem || starts(with: "\"type\":\"response_item\"") else { return }
        let owner = "session:" + session
        let isMessage = isItem && starts(with: "\"role\":\"user\"", within: 400)
        // Codex's own context messages ride as user messages too; only typed ones answer.
        let isTyped = isMessage && line.contains("\"user.text\"")
        let isCall = isItem && !isMessage
            && (starts(with: "\"name\":\"update_plan\"", within: 600) || starts(with: "\"name\":\"request_user_input", within: 600))
        // Any other line of a turn (a tool call, its output, reasoning) is read only for its time.
        let isRead = isContext || isCall || isTyped && !file.sawText || isEvent && (
            starts(with: "\"type\":\"token_count\"") || starts(with: "\"type\":\"task_started\"") || starts(with: "\"type\":\"task_complete\"")
                || starts(with: "\"type\":\"turn_aborted\"") || starts(with: "\"type\":\"error\"") && line.contains("usage_limit"))
        // Codex writes the time first.
        let fields = line.object(first: isRead ? .max : 2), payload = isRead ? fields["payload"].object : JSONObject()
        let at = fields["timestamp"].time ?? 0, type = payload["type"]
        // `rate_limits.rate_limit_reached_type` is null until a limit is hit. A turn that failed on
        // a usage limit says so in its error (`usage_limit_exceeded`).
        let limited = isEvent && isRead && (type == "token_count" ? line.contains("\"rate_limit_reached_type\":\"")
            : (type == "task_complete" || type == "error") && line.contains("usage_limit"))
        let model = isContext ? payload["model"].string : nil
        guard isContext ? model != nil : isRead || at > 0, var s = state.sessions[session] else { return }
        // Bookkeeping lines after a turn's end don't reopen it.
        if at > 0, !limited, s.stoppedAt == nil || type == "task_started" { s.worked(at: at) }
        if limited { s.limited(at: at, note: "Usage limit reached") }
        s.model = model ?? s.model
        if isEvent {
            switch type {
            case "task_started": (s.stoppedAt, s.aborted, s.interrupted) = (nil, false, nil)
            case "task_complete": s.stoppedAt = at
            case "turn_aborted": (s.stoppedAt, s.aborted, s.interrupted) = (at, true, payload["reason"] == "interrupted" ? true : nil)
            case "token_count":
                s.tokens = max(s.tokens, CodexLogParser.freshTotal(payload["info"].object["total_token_usage"]) ?? 0)
            default: break
            }
        }
        state.sessions[session] = s
        touch(owner)

        if isRead, isMessage, let text = payload["content"].firstText {
            file.sawText = true
            firstMessage(text, session)
        }
        // An output answers the question it belongs to; what the person does next, an async one.
        if let question, question.answeredAt == nil, let call = state.pendingCalls[question.id] {
            let isAnswer = call.kind == .question
                ? isItem && !isMessage && !isCall && starts(with: "_output\"", within: 400)
                    && line.prefix(800).strings(after: "\"call_id\":\"", limit: 200).contains { $0.string == question.id }
                : at > question.at && (type == "task_started" || isTyped || isMessage && !line.contains("content_item_kinds"))
            if isAnswer { answered(question.id, call, at: at) }
        }
        if isCall, type == "function_call", let name = payload["name"].string, let id = payload["call_id"].string {
            harnessCall(name, id: id, payload["arguments"].string.flatMap { jsonObject(Data($0.utf8)) } ?? [:], owner: owner, session: session, at: at)
        }
    }
}

// MARK: - Plan lists

extension SessionRec {
    /// The id the harness gave an item, when it can be one here.
    private static func given(_ id: String?) -> String? { id.flatMap { TaskRunID.sanitize($0) == $0 ? $0 : nil } }

    /// Applies a plan tool call to the list.
    mutating func replan(_ tool: String, _ input: [String: Any], at: Double) {
        var list = plan ?? []
        func int(_ value: Any?) -> Int? { (value as? Int) ?? (value as? String).flatMap { Int($0) } }
        func string(_ value: Any?) -> String? { (value as? String) ?? (value as? Int).map(String.init) }
        /// Takes the whole list under `key`, each item titled by its `title` field.
        func replace(_ key: String, _ title: String, ids: Bool = false, tool: String) -> Bool {
            guard let items = input[key] as? [[String: Any]] else { return false }
            var seen: Set<String> = []
            list = items.filter { $0[title] is String }.enumerated().map { i, item in
                let title = item[title] as? String ?? ""
                var id = Self.given(ids ? string(item["id"]) : nil) ?? HarnessText.positionalID(i, title)
                if !seen.insert(id).inserted { id = HarnessText.positionalID(i, title + "\u{1F}\(i)") }
                return PlanEntry(id: id, title: HarnessText.clip(title, HarnessText.titleLength), status: TaskObserver.planStatus(item["status"] as? String))
            }
            planTool = tool
            return true
        }
        /// Marks a step by its position, 1-based.
        func mark(_ step: Int, _ status: TaskPlanItem.Status) { if step >= 1, step <= list.count { list[step - 1].status = status } }
        switch tool {
        case "TodoWrite": _ = replace("todos", "content", ids: true, tool: "todo")
        case "update_plan": _ = replace("plan", "step", tool: "codex-plan")
        case "TaskUpdate":
            guard let i = list.firstIndex(where: { $0.id == string(input["taskId"]) }) else { return }
            if let title = input["subject"] as? String { list[i].title = HarnessText.clip(title, HarnessText.titleLength) }
            if let status = input["status"] as? String { list[i].status = TaskObserver.planStatus(status) }
            if input["status"] as? String == "deleted" { list.remove(at: i) }
        case "mcp__ccd_turn__update_plan":
            // The Claude desktop app's plan tool: the whole list, or steps done and started.
            if replace("items", "content", tool: "desktop-plan") { break }
            let start = int(input["start"])
            for step in (input["done"] as? [Any] ?? []).compactMap(int) { mark(step, .completed) }
            if input["advance"] as? Bool == true {
                if let i = list.firstIndex(where: { $0.status == .inProgress }) { list[i].status = .completed }
                if start == nil, let i = list.firstIndex(where: { $0.status == .pending }) { list[i].status = .inProgress }
            }
            if let start { mark(start, .inProgress) }
        default:
            // The desktop app's turn wrap-up, which checks off the list.
            for i in list.indices where list[i].status == .pending || list[i].status == .inProgress { list[i].status = .completed }
        }
        if list != plan ?? [] { (plan, planAt) = (list, at) }
    }

    /// Adds the item a `TaskCreate` made, now that its id is known.
    mutating func planned(_ title: String, id: String?, at: Double) {
        var list = plan ?? []
        // Claude Code's ids count up from 1 when the result doesn't say.
        let id = Self.given(id) ?? String((list.compactMap { Int($0.id) }.max() ?? 0) + 1)
        let entry = PlanEntry(id: id, title: HarnessText.clip(title, HarnessText.titleLength), status: .pending)
        // A reused id (the list was started over) takes the old item's place.
        if let i = list.firstIndex(where: { $0.id == id }) { list[i] = entry } else { list.append(entry) }
        (plan, planTool, planAt) = (list, "tasks", at)
    }
}
