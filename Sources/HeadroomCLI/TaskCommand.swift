import Foundation
import HeadroomKit

/// `headroom task …`
enum TaskCommand {
    static let planUsage = "headroom task plan [--run ID] [--title T] [--file PATH | -]"
    static let help = """
    usage: \(planUsage)
    \(Verb.all.prefix(6).map { "       headroom task \($0.usage)\n" }.joined())\
           headroom task skip|cancel ID [ID …] [--reason TEXT] [--force]
           headroom task close [--reason TEXT]        (abandon works too)
           headroom task status [--titles]
           headroom task guide
           headroom task adopt RUN
           headroom task hook [--enforce] [--harness claude-code|codex]

    Every report prints a line back: what changed, the run's percent and what is still open
    (--quiet prints nothing). Flags take --flag VALUE or --flag=VALUE.
    The run: --run ID, else $HEADROOM_RUN, else this session ($CLAUDE_CODE_SESSION_ID,
    $CODEX_THREAD_ID, $T3CODE_THREAD_ID). An id may start with RUN: from a [hr:RUN:PATH] tag.
    `headroom task ACTION --help` explains one action.
    """

    static func run(_ args: [String], ctx: TaskContext) -> Int32 {
        let rest = Array(args.dropFirst())
        if args.first == "hook" { return HookCommand.run(rest, ctx: ctx) }
        return ctx.command("task") { () throws(Failure) in
            guard let action = args.first else { throw .help(help, code: .usage) }
            let lines: [String]
            switch action {
            case "--help", "-h", "help": lines = [help]
            case "guide": lines = [guide(run: ctx.run(try parse(rest, "guide", valued: ["--run"])["--run"]))]
            case "status": lines = try status(rest, ctx: ctx)
            case "adopt": lines = try adopt(rest, ctx: ctx)
            case "plan": lines = try plan(rest, ctx: ctx)
            case "close", "abandon": lines = try close(rest, ctx: ctx)
            default:
                guard let verb = Verb.named(action) else {
                    let near = Fuzzy.closest(action, in: TaskOps.actions + ["plan", "status", "guide", "adopt", "close"], limit: 1)
                    throw Failure("unknown command '\(TaskText.display(action, limit: 40))'" + (near.first.map { ". Did you mean \($0)?" } ?? ""), help: help)
                }
                lines = try report(verb, rest, ctx: ctx)
            }
            lines.forEach(ctx.output)
            return .ok
        }
    }

    /// A subcommand's flags and ids. A mistake stops with `NAME: what's wrong. USAGE`; `--help` prints `help` and stops.
    static func parse(_ args: [String], _ name: String, usage: String? = nil, help: String? = nil, valued: [String] = [], flags: [String] = []) throws(Failure) -> Args {
        let a: Args
        do { a = try Args(args, valued: valued, flags: flags) } catch { throw Failure("\(name): \(error.message)" + (usage.map { ". \($0)" } ?? "")) }
        if let help, a.wantsHelp { throw .help(help) }
        return a
    }

    /// A report on tasks: one of `Verb.all`.
    static func report(_ verb: Verb, _ args: [String], ctx: TaskContext) throws(Failure) -> [String] {
        let takes = (verb.options + ["run", "quiet"]).map { "--" + $0 }
        let a = try parse(args, verb.name, usage: "\(verb.name) takes \(takes.joined(separator: ", ")). Usage: headroom task \(verb.usage)", help: verb.help,
                          valued: takes.filter { $0 != "--force" && $0 != "--quiet" }, flags: takes.filter { $0 == "--force" || $0 == "--quiet" })
        let options = a.values.compactMap { flag, given in flag == "--run" ? nil : (String(flag.dropFirst(2)), given.last!) }
        let out = try TaskOps.apply(.init(action: verb.name, ids: a.positional, options: Dictionary(uniqueKeysWithValues: options),
                                          answers: a.values["--option"] ?? [], force: a.has("--force"), run: a["--run"]), ctx: ctx)
        return a.has("--quiet") ? out.tag.map { [$0] } ?? [] : out.tagged
    }

    static let planHelp = """
    usage: \(planUsage) [--quiet]

    Declares the run's tasks from a JSON tree on standard input (or --file PATH) and prints each
    task's tag. Child ids are relative to their parent; ids must be unique.
      headroom task plan <<'EOF'
      {"title": "Refactor auth", "tasks": [
        {"id": "api", "title": "API changes", "effort": "l", "importance": "critical", "children": [
          {"id": "schema", "title": "Schema migration", "effort": "s"},
          {"id": "tests", "title": "API tests", "steps": 4}]},
        {"id": "docs", "title": "Docs", "effort": "xs", "importance": "optional"}]}
      EOF
    Task keys: id, title, effort (xs s m l xl or a number), importance (critical, normal,
    optional), steps (a count), children.
    """

    static func plan(_ args: [String], ctx: TaskContext) throws(Failure) -> [String] {
        let a = try parse(args, "plan", usage: "Usage: \(planUsage)", help: planHelp, valued: ["--run", "--title", "--file"], flags: ["--quiet"])
        guard a.positional.isEmpty || a.positional == ["-"] else { throw Failure("plan takes no ids: it reads the whole tree as JSON. See headroom task plan --help") }
        let run = try ctx.requiredRun(a["--run"]), data = try planInput(file: a["--file"], asked: a.positional == ["-"], ctx: ctx)
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch {
            throw Failure("plan: not valid JSON: \(TaskOps.jsonError(error)). headroom task plan --help shows the format")
        }
        var plan = try TaskOps.plan(json)
        guard !plan.tasks.isEmpty else { throw Failure("plan: no tasks. Give a list under \"tasks\"; headroom task plan --help shows the format") }
        plan.title = TaskText.title(a["--title"]) ?? plan.title
        let before = ctx.events(run)
        if TaskOps.hasPlan(before), let earlier = ctx.fold(before) {
            let old = earlier.nodes.filter { $0.declared && !TaskPath.isImplicit($0.id) }.map(\.id)
            if !old.isEmpty, Set(old).isDisjoint(with: plan.tasks.map(\.id)) {
                let open = TaskEcho.open(earlier).prefix(6).map(\.id).joined(separator: " ")
                plan.warnings.append("run \(run) already had a plan (\(old.list(4))); these tasks were added beside it."
                                     + (open.isEmpty ? "" : " If they replace it, cancel the old ones: headroom task cancel \(open)"))
            }
        }
        return try TaskOps.declare(plan, run: run, heading: "Declared \(RunWords.tasks(plan.tasks.count)) in run \(run). "
                                   + "Put a task's tag in the description of the agent you spawn for it:", nested: true, room: !a.has("--quiet"), ctx: ctx)
    }

    /// The plan's JSON, from `--file` or standard input. `asked`: `-` was given for it.
    private static func planInput(file: String?, asked: Bool, ctx: TaskContext) throws(Failure) -> Data {
        if let file, file != "-" {
            guard let data = FileManager.default.contents(atPath: file) else { throw Failure("plan: can't read \(file)") }
            return data
        }
        guard ctx.input.isPiped else {
            throw Failure("plan reads a JSON tree from standard input, but it's a terminal: pipe it in (headroom task plan <<'EOF' … EOF) or pass --file PATH")
        }
        // A pipe nobody writes to would block for ever: wait a moment, then say so.
        guard let data = ctx.input.readPiped(timeout: asked || file == "-" ? 2000 : 500) else {
            throw Failure("plan: nothing arrived on standard input. Pipe the JSON tree in (headroom task plan <<'EOF' … EOF) or pass --file PATH; headroom task plan --help shows the format")
        }
        return data
    }

    /// `headroom task status`: the caller's run, compact, for an agent.
    static func status(_ args: [String], ctx: TaskContext) throws(Failure) -> [String] {
        let usage = "headroom task status [--titles] [--run ID]"
        let help = "usage: \(usage)\n\nYour run as a compact tree: one line per task, id, state, steps, and how long it has run or its note. "
            + "Finished groups are one line. --titles adds each task's title. Use it to find your place after a context compaction."
        let a = try parse(args, "status", usage: "Usage: \(usage)", help: help, valued: ["--run"], flags: ["--titles"])
        guard a.positional.isEmpty else { throw Failure("status takes no ids; it shows the whole run. Usage: headroom task status [--titles]") }
        let run = try ctx.requiredRun(a["--run"])
        return TaskEcho.status(run, titles: a.has("--titles"), ctx: ctx)
            ?? ["run \(run): nothing reported yet. For work with 3 or more steps, declare a plan: headroom task guide explains how."]
    }

    /// `headroom task adopt RUN`: this harness session reports into an earlier run, after a
    /// resume or /clear gave it a new session id.
    static func adopt(_ args: [String], ctx: TaskContext) throws(Failure) -> [String] {
        let usage = "headroom task adopt RUN"
        let help = "usage: \(usage)\n\nMakes this session report into an earlier run (after a resume or /clear started a new session id). "
            + "Task commands and hooks then use RUN. headroom task adopt with this session's own id undoes it."
        let a = try parse(args, "adopt", usage: "Usage: \(usage)", help: help)
        guard a.positional.count == 1, let target = TaskRunID.sanitize(a.positional[0]) else { throw Failure("adopt needs one run id. Usage: \(usage)") }
        guard let session = RunResolver.harnessSession(environment: ctx.environment) else {
            throw Failure("adopt links this harness session to a run, but no session id is set ($CLAUDE_CODE_SESSION_ID, $CODEX_THREAD_ID, $T3CODE_THREAD_ID). Pass --run \(target) on each command instead")
        }
        let url = RunResolver.aliasURL(session: session, home: ctx.home)
        if target == session {
            try? FileManager.default.removeItem(at: url)
            return ["This session reports into its own run, \(session), again."]
        }
        try ctx.requireReported(target)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data((target + "\n").utf8).write(to: url, options: .atomic)
        } catch {
            throw Failure("could not write \(url.path): \(error.localizedDescription)", code: .failure)
        }
        return ["This session (\(session)) now reports into run \(target)."]
            + (ctx.environment["HEADROOM_RUN"]?.nonEmpty == nil ? [] : ["Note: $HEADROOM_RUN is set and still wins over this."])
            + (TaskEcho.status(target, ctx: ctx) ?? [])
    }

    static let closeHelp = """
    usage: headroom task close [--run ID] [--reason TEXT] [--quiet]

    Closes the run: its open tasks are set aside and it settles with the finished runs. Nothing
    is marked failed, and the agent itself isn't stopped; resuming the session opens it again.
    `headroom task abandon` does the same.
    """

    /// `close` (and its old name, `abandon`): `run.abandon` in the run's journal.
    static func close(_ args: [String], ctx: TaskContext) throws(Failure) -> [String] {
        let a = try parse(args, "close", usage: "Usage: headroom task close [--run ID] [--reason TEXT]", help: closeHelp, valued: ["--run", "--reason"], flags: ["--quiet"])
        guard a.positional.isEmpty else { throw Failure("close takes no task ids: it closes the whole run. Usage: headroom task close [--run ID]") }
        guard let run = ctx.run(a["--run"]) else { throw Failure("close needs a run: pass --run ID or set HEADROOM_RUN") }
        try ctx.requireReported(run)
        try ctx.write([TaskEvent(at: ctx.now(), run: run, source: .agent, op: .abandon(reason: TaskText.note(a["--reason"])))])
        return a.has("--quiet") ? [] : TaskEcho.status(run, ctx: ctx) ?? ["run \(run) closed"]
    }

    static func guide(run: String?) -> String {
        """
        Headroom shows the user a long run as a tree of tasks. Reporting is one short command per step.

        First, which are you?
        - Your prompt carries a tag like [hr:7f3a:api/tests]: you are working on that one task in
          someone else's run. Don't declare a plan. Report with the full id from the tag:
            headroom task start 7f3a:api/tests
            headroom task progress 7f3a:api/tests --step 1/3 --note "fixtures done"
            headroom task done 7f3a:api/tests --evidence "42 tests pass"
          Sub-steps go under it: headroom task add 7f3a:api/tests/fixtures --title "Fixtures"
        - Otherwise you are the orchestrator, in run \(run.map { "\($0) (from your environment; nothing to pass)" } ?? "RUN (pass --run ID or set HEADROOM_RUN)").
          For work under 3 steps, skip all of this.

        Orchestrator:
        1. Declare the plan once, before starting. Ids are paths: api/tests is a child of api.
             headroom task plan <<'EOF'
             {"title": "Refactor auth", "tasks": [
               {"id": "api", "title": "API changes", "effort": "l", "importance": "critical", "children": [
                 {"id": "schema", "title": "Schema migration", "effort": "s"},
                 {"id": "tests", "title": "API tests", "steps": 4}]},
               {"id": "docs", "title": "Docs", "effort": "xs", "importance": "optional"}]}
             EOF
           Effort is relative among siblings (xs s m l xl, default m). A critical task failing fails
           the run; an optional one never blocks it. Parents (api) are derived from their
           children: report on the leaves, not on parents.
        2. Delegating a task: put its tag in the agent's description, e.g.
           "Write the API tests [hr:\(run ?? "RUN"):api/tests]". That agent reports on it; when it returns,
           close the task yourself if it didn't.
        3. Report as you go. Each call answers with the run's percent and what is still open.
             headroom task start api/schema
             headroom task progress api/tests --step 2/4 --note "auth cases pass"
             headroom task done api/schema api/tests --evidence "migration applied, 12 tests pass"
             headroom task wait docs --for input --note "need the staging token"
             headroom task wait release/submit --for you --note "submit in App Store Connect"   (only the user can do it)
             headroom task add api/rate-limit --title "Rate limiting" --effort s   (work you find)
        4. Outcomes: done = finished; fail --reason = tried and couldn't; skip = not needed after
           all; cancel = dropped because the plan changed. Worked around a failure another way?
           fail ID --reason … --instead NEW (and add NEW): the run isn't failed while NEW holds.
           Before you stop, give every task an outcome, including ones you never started.
        5. Lost your place (after a context compaction)? headroom task status shows the run.
        """
    }
}

/// `headroom tasks`
enum TasksCommand {
    /// `keepWatching` sees each frame drawn and says whether to draw another.
    static func run(_ args: [String], ctx: TaskContext, keepWatching: (String) -> Bool = { _ in true }) -> Int32 {
        ctx.command("tasks") { () throws(Failure) in
            let a = try Args(args, valued: ["--run"], flags: ["--all", "--json", "--watch"])
            if let stray = a.positional.first { throw Failure("unexpected '\(stray)'") }
            let only = a["--run"].flatMap(TaskRunID.sanitize)
            // Not every run instead, when the id names none (an empty one is no id, as everywhere).
            if let asked = a["--run"]?.nonEmpty, only == nil { throw Failure("bad --run '\(TaskText.display(asked, limit: 60))': \(TaskContext.badRunID)") }
            while true {
                let (runs, live) = ctx.runs(only: only, all: a.has("--all"))
                var frame = a.has("--json") ? ctx.json(runs)
                    : TaskRender(style: ctx.style, now: ctx.now()).render(runs, live: live, all: a.has("--all") || only != nil)
                if a.has("--watch"), !a.has("--json"), ctx.style == .ansi { frame = "\u{1B}[H\u{1B}[2J" + frame }
                ctx.output(frame)
                guard a.has("--watch"), keepWatching(frame) else { return .ok }
                // A minute at most, so ages, stale marks and the forecast stay current.
                ctx.waitForTasks(runs.map(\.id), timeout: 60)
            }
        }
    }
}
