import Foundation
import HeadroomKit

/// `headroom task hook`: turns a harness hook payload on standard input into task events.
/// Always exits 0 and prints nothing, except the blocking JSON an enforcing Stop hook sends and
/// the context a SessionStart hook hands back. Unknown events and missing or odd fields are
/// ignored, never an error. Every call records the harness's heartbeat.
///
/// Claude Code payloads (code.claude.com/docs/en/hooks): every event has `session_id`,
/// `transcript_path`, `cwd`, `hook_event_name`; `Notification` adds `notification_type`, `message`,
/// `title`; `SubagentStart` adds `agent_id`, `agent_type`; `SubagentStop` adds those plus
/// `agent_transcript_path`, `stop_hook_active`, `last_assistant_message`; `Stop` adds
/// `stop_hook_active`, `background_tasks`; `SessionStart` adds `source` (`startup`, `resume`,
/// `clear`, `compact`); `SessionEnd` adds `reason`. Codex sends the same names (plus `turn_id`,
/// `model`) and has `PermissionRequest` where Claude Code has `Notification`.
struct HookCommand {
    var payload: [String: Any]
    var run: String
    var now: Date
    var ctx: TaskContext

    static func run(_ args: [String], ctx: TaskContext) -> Int32 {
        let a = try? Args(args, valued: ["--harness", "--run"], flags: ["--enforce"]), now = ctx.now()
        guard let payload = ctx.input.readObject(timeout: 2000), let event = payload["hook_event_name"] as? String else { return .ok }
        HookInstaller.recordHeartbeat(AgentHarness(rawValue: a?["--harness"] ?? "") ?? .claudeCode, at: now, store: ctx.home)
        // The same order as every `headroom task` command, so both name the same run.
        guard let run = ctx.run(a?["--run"], session: payload["session_id"] as? String) else { return .ok }
        let hook = HookCommand(payload: payload, run: run, now: now, ctx: ctx)
        if event == "SessionStart" {
            let answer = hook.sessionStart().flatMap { jsonText(["hookSpecificOutput": ["hookEventName": event, "additionalContext": $0]]) }
            answer.map(ctx.output)
            return .ok
        }
        let exists = ctx.exists(run), block = event == "Stop" && exists && a?.has("--enforce") == true ? hook.unfinished() : nil
        guard let op = hook.op(event, blocked: block != nil) else { return .ok }
        // Lifecycle noise alone doesn't start a run: only agents, or a run already declared, do.
        if !exists { guard case .attempt = op else { return .ok } }
        let meta = exists ? hook.moved() : hook.begun(harness: a?["--harness"] ?? "claude-code")
        try? ctx.write([meta, op].compactMap(\.self).map { TaskEvent(at: now, run: run, source: .hook, op: $0) })
        if let block { ctx.output(jsonText(["decision": "block", "reason": block]) ?? "") }
        return .ok
    }

    private func text(_ key: String) -> String? { (payload[key] as? String)?.nonEmpty }

    /// Claude Code names subagent transcripts `agent-<agentId>.jsonl`; the observer keys attempts
    /// `agent:<agentId>`, so the hook does too.
    private var agent: String? { text("agent_id").map { "agent:" + ($0.hasPrefix("agent-") ? String($0.dropFirst(6)) : $0) } }

    /// What each event says of the run; nil for what says nothing.
    private func op(_ event: String, blocked: Bool) -> TaskEvent.Op? {
        func asks(_ note: String) -> TaskEvent.Op { .wait(task: nil, attempt: agent, reason: .input, note: note) }
        switch event {
        case "Notification":
            guard let type = text("notification_type"), HookInstaller.inputNotifications.contains(type) else { return nil }
            return asks(TaskText.clean(text("message"), limit: 160) ?? type)
        case "PermissionRequest": return asks(TaskText.clean(text("tool_name"), limit: 80).map { "permission for \($0)" } ?? "permission")
        case "UserPromptSubmit": return .resume
        // No title: the observer's (the agent's description) is better, and the fold falls back to the type.
        case "SubagentStart": return agent.map { .attempt(.init(key: $0, kind: .agent, agentType: text("agent_type"))) }
        // The harness's own helpers (prompt suggestions, /btw) stop with no agent type.
        case "SubagentStop": return text("agent_type") == nil ? nil : agent.map { .attemptEnd(attempt: $0, outcome: .ok) }
        case "Stop": return .stop(blocked: blocked)
        case "SessionEnd": return .end
        default: return nil
        }
    }

    // MARK: Run metadata

    private var here: Place { Place(environment: ctx.environment, cwd: text("cwd")) }

    private func begun(harness: String) -> TaskEvent.Op {
        .meta(title: nil, project: here.cwd.map(Place.project), harness: harness, host: here.host, cwd: here.cwd)
    }

    /// The session's app or folder, when it isn't the one last recorded.
    private func moved() -> TaskEvent.Op? {
        guard here.host != nil || here.cwd != nil else { return nil }
        // Only `run.meta` lines say where a session runs: the rest needn't be decoded to find the last.
        let journal = (try? Data(contentsOf: TaskJournal.url(run: run, stream: .journal, home: ctx.home))) ?? Data(), meta = Data("run.meta".utf8)
        let last = Place(recorded: journal.split(separator: 0x0A).filter { $0.range(of: meta) != nil }.flatMap { TaskJournal.decode(Data($0)) })
        guard here.moved(from: last) else { return nil }
        return .meta(title: nil, project: nil, harness: nil, host: here.host ?? last.host, cwd: here.cwd ?? last.cwd)
    }

    // MARK: Answers

    /// The reason to send the agent back, when declared tasks are still running with nobody on
    /// them. Never twice in a row (not when the run's last event is a block already), and a task
    /// reported on since the last block, in the same turn, has been answered for. Work still
    /// running in the background (agents, shells) is a fine reason to stop.
    private func unfinished() -> String? {
        guard payload["stop_hook_active"] as? Bool != true, (payload["background_tasks"] as? [Any])?.isEmpty ?? true else { return nil }
        let events = ctx.events(run)
        let ordered = events.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        func isBlock(_ e: TaskEvent) -> Bool { e.op == .stop(blocked: true) }
        if let last = ordered.last, isBlock(last) { return nil }
        var block = ordered.last(where: isBlock)?.at
        if let asked = block, let resumed = ordered.last(where: { $0.op == .resume })?.at, resumed > asked { block = nil }
        let open = (ctx.fold(events)?.nodes ?? []).filter { n in
            n.declared && n.leaf && n.state == .running && n.attempts.active == 0 && !(block.map { (n.lastActivityAt ?? .distantPast) > $0 } ?? false)
        }
        guard !open.isEmpty else { return nil }
        return "Headroom: these tasks are still marked running: \(open.map(\.id).list(8) { " and \($0) more" }). Give each an outcome before stopping: "
            + "`headroom task done ID --evidence …`, `fail ID --reason …`, `skip ID` or `cancel ID` (several ids per call are fine). "
            + "If one is still being worked on in the background (a subagent or a command you started), say so instead and stop: "
            + "`headroom task progress ID --note \"running in the background\"`. If you need the user: `headroom task wait ID --for input --note …`."
    }

    /// After a compaction, resume or /clear: the run's tree for the agent, or, for a new session
    /// with no plan, a pointer to an unfinished run in the same folder it could adopt.
    private func sessionStart() -> String? {
        guard let source = text("source"), ["compact", "resume", "clear"].contains(source) else { return nil }
        let events = ctx.events(run)
        if TaskOps.hasPlan(events), let r = ctx.fold(events) {
            return (["Headroom: this session reports progress on run \(run) with `headroom task`. Where it stands:"] + TaskEcho.status(r, now: now)
                    + ["Keep reporting as you go (start, progress, done …) and give every task an outcome before you stop. `headroom task status` shows this again."])
                .joined(separator: "\n")
        }
        guard source != "compact", let cwd = here.cwd, let earlier = earlierRun(in: cwd) else { return nil }
        return "Headroom: run \(earlier.id) in this folder still has open tasks (\(TaskEcho.open(earlier).map(\.id).list(4))). "
            + "If this session continues that work, run `headroom task adopt \(earlier.id)` and keep reporting into it; otherwise ignore this."
    }

    /// The most recent unfinished run with a plan whose metadata names `cwd`, from the last 12 hours.
    private func earlierRun(in cwd: String) -> TaskRun? {
        let runs = TaskJournal.runs(home: ctx.home, modifiedSince: now.addingTimeInterval(-12 * 3600)).filter { $0 != run }.compactMap { id -> TaskRun? in
            guard let data = try? Data(contentsOf: TaskJournal.url(run: id, stream: .journal, home: ctx.home)) else { return nil }
            let events = TaskJournal.decode(data)
            return Place(recorded: events).cwd == cwd && TaskOps.hasPlan(events) ? ctx.fold(events) : nil
        }
        return runs.filter { !$0.state.isTerminal && !TaskEcho.open($0).isEmpty }.max { $0.updatedAt < $1.updatedAt }
    }
}

/// `headroom hooks install|uninstall|status`: the CLI face of `HookInstaller` and
/// `AgentInstructions`, which the app's Settings call too.
enum HooksCommand {
    static let help = """
    usage: headroom hooks install|uninstall|status [--codex] [--enforce] [--instructions] [--settings PATH] [--project]

    install         adds hooks that run `headroom task hook` on Notification, UserPromptSubmit,
                    SubagentStart, SubagentStop, Stop, SessionEnd and SessionStart to
                    ~/.claude/settings.json ($CLAUDE_CONFIG_DIR; --project: ./.claude/settings.json),
                    and lets `headroom task …` run without a permission prompt. --enforce makes
                    Stop send the agent back, once, when tasks it declared are still running with
                    nothing working on them.
    --codex         Codex instead: ~/.codex/hooks.json ($CODEX_HOME), with PermissionRequest for
                    Notification. Codex asks you to trust new hooks in /hooks.
    --instructions  also adds (or removes) a few lines asking the agent to run `headroom task guide`
                    to ~/.claude/CLAUDE.md (Codex: ~/.codex/AGENTS.md).
    uninstall       removes only Headroom's entries.
    status          shows what is installed and when a hook last ran.
    Files are backed up beside themselves before the first change and written through symlinks.
    """

    static func run(_ args: [String], ctx: TaskContext, executable: String? = nil) -> Int32 {
        ctx.command("hooks") { () throws(Failure) in
            if ["--help", "-h"].contains(args.first) { throw .help(help) }
            let a = try Args(args, valued: ["--settings"], flags: ["--project", "--codex", "--enforce", "--instructions"])
            if a.wantsHelp { throw .help(help) }
            let env = ctx.environment, harness: AgentHarness = a.has("--codex") ? .codex : .claudeCode, enforce = a.has("--enforce")
            let userHome = URL(fileURLWithPath: env["HOME"] ?? NSHomeDirectory(), isDirectory: true)
            let cwd = URL(fileURLWithPath: env["PWD"] ?? FileManager.default.currentDirectoryPath, isDirectory: true)
            let settings = a["--settings"].map { URL(fileURLWithPath: $0, relativeTo: cwd).standardizedFileURL }
                ?? HookInstaller.settingsURL(harness, userHome: userHome, environment: env, project: a.has("--project") ? cwd : nil)
            // The agent's instructions go with the hooks when asked for, once the hooks are settled.
            func write(_ hooks: () throws(HookInstaller.Failure) -> String,
                       _ instructions: (AgentHarness, URL, [String: String]) throws(HookInstaller.Failure) -> String) throws(Failure) {
                do {
                    ctx.output(try hooks())
                    if a.has("--instructions") { ctx.output(try instructions(harness, userHome, env)) }
                } catch { throw Failure(error.message, code: .failure) }
            }
            switch a.positional {
            case ["status"]: status(harness, settings: settings, userHome: userHome, ctx: ctx).forEach(ctx.output)
            case ["install"]:
                // Wherever this binary really lives, when it isn't installed.
                let binary = executable ?? HookInstaller.defaultBinary(userHome: userHome)
                    ?? (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments.first ?? "headroom")).resolvingSymlinksInPath().path
                try write({ () throws(HookInstaller.Failure) in try HookInstaller.install(harness, enforce: enforce, binary: binary, settings: settings) },
                          AgentInstructions.add)
                ctx.output(ctx.style.dim("  runs: \(HookInstaller.hookCommand(binary: binary, enforce: enforce, harness: harness))"))
                if harness == .codex { ctx.output(ctx.style.dim("  Codex runs new hooks only once you trust them: open /hooks in Codex.")) }
            case ["uninstall"]:
                try write({ () throws(HookInstaller.Failure) in try HookInstaller.uninstall(harness, settings: settings) }, AgentInstructions.remove)
            default: throw .help(help, code: .usage)
            }
            return .ok
        }
    }

    private static func status(_ harness: AgentHarness, settings: URL, userHome: URL, ctx: TaskContext) -> [String] {
        let s = HookInstaller.status(harness, settings: settings, store: ctx.home), install = "`headroom hooks install\(harness == .codex ? " --codex" : "")"
        let title = "\(harness.displayName) hooks in \(settings.path):"
        guard let commands = HookInstaller.installedCommands(harness, settings: settings) else {
            return [title, "  The file isn't JSON Headroom can read; fix it, then run \(install)`."]
        }
        let beat = s.lastEventAt.map { "last hook event \($0.age(ctx.now())) ago" } ?? "no hook has run yet"
        let instructions = AgentInstructions.status(harness, userHome: userHome, environment: ctx.environment)
        let notes = [
            s.installed ? "All \(s.totalEvents) installed · \(beat)." : s.installedEvents == 0 ? "Not installed: run \(install)`."
                : "\(s.installedEvents) of \(s.totalEvents) installed: run \(install)` again · \(beat).",
            s.enforcing ? "Stop sends unfinished tasks back (--enforce)." : nil,
            harness != .claudeCode || s.installedEvents == 0 ? nil : s.allowsReports ? "`headroom task …` runs without a permission prompt."
                : "`headroom task …` may ask for permission: run `headroom hooks install` again to allow it.",
            "Agent instructions: " + (instructions.present ? "in \(instructions.path)." : "not in \(instructions.path); \(install) --instructions` adds them."),
        ]
        return [title] + commands.map { "  \($0.command == nil ? "✗" : "✓") \($0.event.pad(18)) \($0.command ?? "not installed")" } + notes.compactMap(\.self)
    }
}
