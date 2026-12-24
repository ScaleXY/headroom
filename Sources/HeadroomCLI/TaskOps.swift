import Foundation
import HeadroomKit

/// One action on tasks, as `headroom task` and the MCP tool `update_task` both take it: its
/// options, the event it becomes, and the words that answer it.
struct Verb: Sendable {
    var name: String
    /// Follows `headroom task `.
    var usage: String
    var about: String
    /// Without dashes, in the order errors list them. Every verb also takes `run` and `quiet`.
    var options: [String] = []
    /// Takes several ids at once.
    var several = false
    /// For a verb that closes tasks, how it leaves them: "failed", and the mark for it.
    var closes: (mark: String, word: String)?
    var op: @Sendable (_ task: String, TaskOps.Request) throws(Failure) -> TaskEvent.Op
    /// The first words of the echo, what changed, when there is more to say than `closes` does. `names`: the tasks, or how many.
    var echo: (@Sendable (_ names: String, TaskOps.Request, _ after: TaskRun) -> String)?

    static let all = [
        Verb(name: "add", usage: "add ID --title T [--effort xs|s|m|l|xl|N] [--importance critical|normal|optional] [--steps N]",
             about: "Declares a task you discovered, or changes a declared one's title, effort, importance or steps. A new task needs --title. Effort is relative among siblings: xs s m l xl (1 2 4 8 16) or a number.",
             options: ["title", "effort", "importance", "steps"],
             op: { task, q throws(Failure) in .add(try TaskOps.spec(task) { q.options[$0] }) }),
        Verb(name: "start", usage: "start ID [ID …]", about: "Marks tasks as being worked on.", several: true,
             op: { task, _ in .start(task: task) },
             echo: { names, _, _ in "started \(names)" }),
        Verb(name: "progress", usage: "progress ID [--step K/N] [--fraction F] [--note TEXT]",
             about: "Reports how far a task has got: --step K/N (K of N steps done; K alone once N is known), --fraction F (0 to 1), --note TEXT (up to 400 characters).",
             options: ["step", "fraction", "note"],
             op: { task, q throws(Failure) in
                 let (step, total) = try TaskOps.steps(q.options["step"]), fraction = q.options["fraction"].flatMap(Double.init)
                 if let f = q.options["fraction"], !(fraction.map { (0...1).contains($0) } ?? false) {
                     throw Failure("bad --fraction '\(f)': use a number from 0 to 1, e.g. 0.4")
                 }
                 return .progress(task: task, step: step, total: total, fraction: fraction, note: q.note("note"))
             },
             echo: { task, q, after in
                 let n = after.nodes.first { $0.id == task }
                 if q.options["step"] != nil, let s = n?.steps { return "\(task) \(s.done)/\(s.total)" }
                 if q.options["fraction"] != nil, let f = n?.fraction { return "\(task) \(f.percent)" }
                 return "\(task) noted"
             }),
        Verb(name: "wait", usage: "wait ID --for input|dependency|limit|you [--note TEXT] [--option ANSWER …]",
             about: "Marks a task as blocked on a person's answer now (input), another task (dependency) or a usage limit (limit); --for you marks work only the user can do (submit, sign, approve), which never blocks you and never asks. --option offers an answer the user can pick; repeat it for each.",
             options: ["for", "note", "option"],
             op: { task, q throws(Failure) in
                 guard let reason = q.options["for"].flatMap(TaskWaitReason.init(rawValue:)) else {
                     throw Failure("wait needs --for input (a question for the user now), dependency (another task), limit (a usage limit) or you (work only the user can do)")
                 }
                 let offered = q.answers.compactMap(TaskText.title)
                 return .wait(task: task, attempt: nil, reason: reason, note: q.note("note"), options: offered.isEmpty ? nil : offered)
             },
             echo: { task, q, _ in q.options["for"] == "you" ? "\(task) is the user's to do (it never holds you up)" : "\(task) waiting on \(q.options["for"]!)" }),
        Verb(name: "done", usage: "done ID [ID …] [--evidence TEXT] [--force]",
             about: "Closes tasks as finished. --evidence says what shows it: tests passing, a commit, a URL.",
             options: ["evidence", "force"], several: true, closes: ("✓", "done"),
             op: { task, q in .done(task: task, evidence: q.note("evidence")) }),
        Verb(name: "fail", usage: "fail ID [ID …] --reason TEXT [--instead NEW] [--force]",
             about: "Closes tasks you tried and couldn't finish. --reason is required. --instead NEW names the task taking over (another way to the same end), so the run isn't marked failed while NEW goes on.",
             options: ["reason", "force", "instead"], several: true, closes: ("✗", "failed"),
             op: { task, q throws(Failure) in
                 guard let reason = q.note("reason") else { throw Failure("fail needs --reason TEXT: say what went wrong") }
                 if let next = q.options["instead"], !TaskPath.isValid(next) || next == task {
                     throw Failure("bad --instead '\(next.shown(60))': name the task taking over, e.g. --instead api/fallback")
                 }
                 return .fail(task: task, reason: reason, instead: q.options["instead"])
             },
             echo: { names, q, after in
                 guard let next = q.options["instead"] else { return "✗ \(names) failed" }
                 return "↷ \(names) failed, replaced by \(next)" + (after.nodes.contains { $0.id == next } ? "" : " (add it: headroom task add \(next) --title …)")
             }),
        Verb(name: "skip", usage: "skip ID [ID …] [--reason TEXT] [--force]", about: "Closes tasks you decided aren't needed.",
             options: ["reason", "force"], several: true, closes: ("⊘", "skipped"),
             op: { task, q in .skip(task: task, reason: q.note("reason")) }),
        Verb(name: "cancel", usage: "cancel ID [ID …] [--reason TEXT] [--force]", about: "Closes tasks dropped because the plan changed.",
             options: ["reason", "force"], several: true, closes: ("⊘", "cancelled"),
             op: { task, q in .cancel(task: task, reason: q.note("reason")) }),
    ]

    static func named(_ name: String) -> Verb? { all.first { $0.name == name } }

    var help: String {
        "usage: headroom task \(usage) [--run ID] [--quiet]\n\n\(about)"
            + (closes == nil ? "" : "\nA task with open tasks under it isn't closed unless you pass --force, which closes them the same way.")
            + (several ? "\nTakes several ids at once: headroom task \(name) a b c." : "")
            + "\nPrints one line back: what changed, the run's percent and what is still open (--quiet: nothing)."
    }
}

/// The operations `headroom task …` and the MCP server share: options in, checked against the
/// run as it stands, events out, and a line back.
enum TaskOps {
    static let actions = Verb.all.map(\.name)

    struct Request {
        var action: String
        var ids: [String]
        /// Flag values, without the dashes.
        var options: [String: String] = [:]
        /// `wait --option`: answers offered.
        var answers: [String] = []
        var force = false
        /// `--run`.
        var run: String?

        func note(_ option: String) -> String? { TaskText.note(options[option]) }
    }

    struct Outcome {
        /// `add`: the new task's tag.
        var tag: String?
        /// The echo: at most three lines.
        var lines: [String]
        /// The echo, after the tag.
        var tagged: [String] { lines.prefix(1).map { [tag, $0].compactMap(\.self).joined(separator: " ") } + lines.dropFirst() }
    }

    static func badID(_ id: String) -> Failure {
        Failure("bad task id '\(id.shown(60))': use letters, digits, '.', '_' and '-', with '/' between parts (api/tests)")
    }

    /// Checks the request against the run, appends its events and folds the run for the echo.
    static func apply(_ q: Request, ctx: TaskContext) throws(Failure) -> Outcome {
        guard let verb = Verb.named(q.action) else { throw Failure("unknown task action '\(q.action)'") }
        guard !q.ids.isEmpty else { throw Failure("\(q.action) needs a task id. Usage: headroom task \(verb.usage)") }
        if q.ids.count > 1, !verb.several {
            let others = Verb.all.filter(\.several).map(\.name).sorted().joined(separator: ", ")
            throw Failure("\(q.action) takes one task id (\(q.ids.count) given); only \(others) take several")
        }
        let (run, paths) = try targets(q, ctx: ctx)
        let before = ctx.events(run), folded = ctx.fold(before)
        try check(q, verb, paths: paths, run: run, events: before, nodes: folded?.nodes ?? [])
        // Children first, so each keeps its own outcome when a parent closes in the same call.
        let ordered = verb.closes == nil ? paths : paths.ordered { -TaskPath.depth($0) }
        let now = ctx.now()
        var events: [TaskEvent] = []
        for p in ordered { events.append(TaskEvent(at: now, run: run, source: .agent, op: try verb.op(p, q))) }
        events = withMeta(events, run: run, ctx: ctx)
        try ctx.write(events)
        guard let after = ctx.fold(before + events) else { return Outcome(lines: []) }
        if q.action == "add" {
            let changed = folded?.nodes.contains { $0.id == paths[0] } == true ? "updated" : "added"
            return Outcome(tag: TaskRef(run: run, path: paths[0]).tag, lines: TaskEcho.lines(changed: changed, touched: paths, run: after, ctx: ctx))
        }
        let names = paths.count <= 3 ? paths.joined(separator: ", ") : "\(paths.count) tasks"
        let changed = verb.echo?(names, q, after) ?? verb.closes.map { "\($0.mark) \(names) \($0.word)" } ?? names
        return Outcome(lines: TaskEcho.lines(changed: changed, touched: paths, run: after, ctx: ctx))
    }

    /// The run and paths the ids name. A `RUN:` prefix must name a run that exists, or this one.
    static func targets(_ q: Request, ctx: TaskContext) throws(Failure) -> (run: String, paths: [String]) {
        let explicit = q.run?.nonEmpty, current = ctx.run(explicit)
        if let explicit, current == nil { throw Failure("bad --run '\(explicit)': \(TaskContext.badRunID)") }
        var run = explicit == nil ? nil : current
        var paths: [String] = []
        for id in q.ids {
            let ref = TaskRef(id)
            if explicit == nil {
                if let ref, ref.run != current, !ctx.exists(ref.run) {
                    throw Failure("no run '\(ref.run)' (from the '\(ref.run):' in \(id)). Task ids use '/' between parts, e.g. \(ref.run)/\(ref.path); "
                                  + "a RUN: prefix is only for the run in a [hr:RUN:PATH] tag")
                }
                if ref == nil, id.contains(":") { throw badID(id) }
                let named = if let ref { ref.run } else { try ctx.requiredRun(nil) }
                if let run, run != named { throw Failure("one call reports on one run, but these ids name \(run) and \(named): make one call per run") }
                run = named
            }
            let path = ref?.path ?? id
            guard TaskPath.isValid(path) else { throw badID(path) }
            if !paths.contains(path) { paths.append(path) }
        }
        return (run!, paths)
    }

    /// Refuses what would silently do the wrong thing: an unknown id once a plan exists, a new
    /// task with no title, closing a task with open children, a step count with no total.
    static func check(_ q: Request, _ verb: Verb, paths: [String], run: String, events: [TaskEvent], nodes: [TaskNode]) throws(Failure) {
        let first = nodes.first { $0.id == paths[0] }
        if q.action == "add" {
            guard first != nil || TaskText.title(q.options["title"]) != nil else {
                throw Failure("add needs --title T for a new task (\(paths[0]) isn't in run \(run) yet)")
            }
            return
        }
        if hasPlan(events), let p = paths.first(where: { p in !nodes.contains { $0.id == p } }) { throw unknownTask(p, run: run, nodes: nodes) }
        if q.action == "progress", let s = q.options["step"], !s.contains("/"), let k = Int(s.trimmingCharacters(in: .whitespaces)) {
            guard let total = first?.steps?.total else {
                throw Failure("\(paths[0]) has no step total, so --step \(s) can't say how far it is: pass --step \(s)/N (N steps in all)")
            }
            if k > total { throw Failure("--step \(k) is more than \(paths[0])'s \(total) steps: pass --step \(k)/N with the new total") }
        }
        guard let outcome = verb.closes?.word, !q.force else { return }
        // Each open task under the ids given, with the nearest of them.
        let left = nodes.filter { $0.isOpenLeaf && !paths.contains($0.id) }
        let open = paths.flatMap { p in left.filter { n in paths.filter { TaskPath.contains($0, n.id) }.max { $0.count < $1.count } == p } }
        guard !open.isEmpty else { return }
        throw Failure("\(paths.joined(separator: " ")) still has open tasks under it: "
                      + "\(open.map { "\($0.id) (\($0.state.rawValue))" }.list(6) { " and \($0) more" }). Closing it would mark them \(outcome) too. "
                      + "Give each its own outcome first (headroom task done ID …, or fail/skip/cancel), or pass --force to mark them all \(outcome).")
    }

    static func unknownTask(_ p: String, run: String, nodes: [TaskNode]) -> Failure {
        let near = Fuzzy.closest(p, in: nodes.map(\.id).filter { !TaskPath.isImplicit($0) }), open = nodes.filter(\.isOpenLeaf).map(\.id)
        let hint = !near.isEmpty ? " Did you mean \(near.joined(separator: " or "))?" : open.isEmpty ? "" : " Open tasks: \(open.list(6))."
        return Failure("no task \(p) in run \(run).\(hint) Once a plan exists only plan and add create tasks; to add this one: headroom task add \(p) --title \"…\"")
    }

    // MARK: Options

    /// `K` or `K/N`, with K ≤ N.
    static func steps(_ s: String?) throws(Failure) -> (Int?, Int?) {
        guard let s else { return (nil, nil) }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard (1...2).contains(parts.count), let k = parts[0], k >= 0, parts.count == 1 || (parts[1] ?? 0) > 0 else {
            throw Failure("bad --step '\(s)': use K/N, K steps done of N, e.g. --step 2/4")
        }
        let n = parts.count == 2 ? parts[1] : nil
        if let n, k > n { throw Failure("bad --step '\(s)': K can't be more than N. Pass the new total if the task grew, e.g. --step \(k)/\(k == .max ? k : k + 1)") }
        return (k, n)
    }

    /// A task's fields. `plan` names the field the way the plan JSON does, and the task.
    static func spec(_ path: String, plan: Bool = false, _ value: (String) -> String?) throws(Failure) -> TaskEvent.TaskSpec {
        func read<T>(_ field: String, _ fix: String, _ parse: (String) -> T?) throws(Failure) -> T? {
            guard let s = value(field) else { return nil }
            guard let parsed = parse(s) else { throw Failure("\(plan ? "plan: task \(path): bad " : "bad --")\(field) '\(s)': \(fix)") }
            return parsed
        }
        return TaskEvent.TaskSpec(id: path, title: TaskText.title(value("title")),
                                  effort: try read("effort", "use xs, s, m, l, xl or a positive number", TaskEffort.parse),
                                  importance: try read("importance", "use critical, normal or optional", TaskImportance.init(rawValue:)),
                                  steps: try read("steps", "use a positive whole number") { Int($0).flatMap { $0 > 0 ? $0 : nil } })
    }

    // MARK: Plans

    struct Plan {
        var title: String?
        var project: String?
        var tasks: [TaskEvent.TaskSpec] = []
        /// What was ignored, as sentences.
        var warnings: [String] = []
    }

    /// What people often write instead.
    static let keyHints = ["subtasks": "children", "items": "children", "name": "title", "label": "title", "weight": "effort", "size": "effort",
                           "priority": "importance", "total": "steps"]

    /// A plan: `{"title", "project", "tasks": [task]}` or a bare `[task]`, where a task is
    /// `{"id", "title", "effort", "importance", "steps", "children": [task]}`. Child ids are
    /// relative to their parent unless they already start with it. Ids must be unique.
    static func plan(_ json: Any) throws(Failure) -> Plan {
        var plan = Plan(), seen: Set<String> = []
        func ignore(_ obj: [String: Any], but known: [String], _ place: String) {
            for k in obj.keys.sorted() where !known.contains(k) {
                plan.warnings.append("ignored \"\(k.shown(40))\" in \(place)" + (keyHints[k].map { " (use \"\($0)\")" } ?? ""))
            }
        }
        func walk(_ list: Any, under parent: String?) throws(Failure) {
            guard let items = list as? [Any] else { throw Failure("plan: \(parent.map { "children of \($0)" } ?? "tasks") must be a list") }
            for item in items {
                guard let obj = item as? [String: Any] else { throw Failure("plan: each task must be an object like {\"id\": \"api\", \"title\": \"API\"}") }
                guard let raw = string(obj["id"])?.nonEmpty else {
                    let named = string(obj["title"]) ?? string(obj["name"])
                    throw Failure("plan: every task needs an id" + (named.map { " (the one titled \"\($0.shown(40))\" has none)" } ?? ""))
                }
                let id = parent.map { raw.hasPrefix($0 + "/") ? raw : "\($0)/\(raw)" } ?? raw
                guard TaskPath.isValid(id) else { throw Failure("plan: " + badID(id).message) }
                guard seen.insert(id).inserted else { throw Failure("plan: task id \(id) appears twice; every id must be unique") }
                ignore(obj, but: ["id", "title", "effort", "importance", "steps", "children", "tasks"], "task \(id)")
                // No title stays none: the fold names a new task after its id, and a task planned
                // before (named again only to nest work under it) keeps the title it has.
                plan.tasks.append(try spec(id, plan: true) { string(obj[$0]) })
                if let children = obj["children"] ?? obj["tasks"] { try walk(children, under: id) }
            }
        }
        if let obj = json as? [String: Any] {
            ignore(obj, but: ["title", "project", "tasks", "children"], "the plan")
            (plan.title, plan.project) = (TaskText.title(string(obj["title"])), TaskText.title(string(obj["project"])))
            try walk(obj["tasks"] ?? obj["children"] ?? [], under: nil)
        } else {
            try walk(json, under: nil)
        }
        return plan
    }

    /// Writes a plan and says what it declared: `heading`, each task's tag (under its parent's when
    /// `nested`), what to note, and the room left in the 5-hour window.
    static func declare(_ plan: Plan, run: String, heading: String, nested: Bool = false, room: Bool = true, ctx: TaskContext) throws(Failure) -> [String] {
        let before = ctx.events(run), now = ctx.now()
        let events = withMeta(plan.tasks.map { TaskEvent(at: now, run: run, source: .agent, op: .add($0)) }, run: run,
                              title: plan.title, project: plan.project, last: Place(recorded: before), ctx: ctx)
        try ctx.write(events)
        let tags = plan.tasks.map { t in
            String(repeating: "  ", count: nested ? TaskPath.depth(t.id) + 1 : 0) + TaskRef(run: run, path: t.id).tag + "  " + (t.title ?? TaskPath.last(t.id))
        }
        let left = room ? ctx.fold(before + events).flatMap { TaskEcho.room($0, ctx: ctx) } : nil
        return [heading] + tags + plan.warnings.map { "note: " + $0 } + (left.map { [$0] } ?? [])
    }

    /// JSON scalars as the strings the flag parser would see.
    static func string(_ v: Any?) -> String? {
        switch v {
        case let s as String: s
        case let n as NSNumber where CFGetTypeID(n) == CFBooleanGetTypeID(): n.boolValue ? "true" : "false"
        case let n as NSNumber: n.stringValue
        default: nil
        }
    }

    /// The parser's own words for why `data` isn't JSON.
    static func jsonError(_ error: Error) -> String {
        let ns = error as NSError
        let text = (ns.userInfo[NSDebugDescriptionErrorKey] as? String) ?? ns.localizedDescription
        return text.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    // MARK: Run metadata

    /// Whether the run's journal has a declared plan: a task added by an agent or a person.
    static func hasPlan(_ events: [TaskEvent]) -> Bool {
        events.contains { e in
            if case .add = e.op { e.source == .agent || e.source == .user } else { false }
        }
    }

    /// The run's metadata in front of its first event, so every run knows its project, harness,
    /// host app and folder; with the `last` place known, also whenever that changed.
    static func withMeta(_ events: [TaskEvent], run: String, title: String? = nil, project: String? = nil, last: Place? = nil,
                         ctx: TaskContext) -> [TaskEvent] {
        let events = events + ThreadLink.update(run: run, home: ctx.home, environment: ctx.environment, at: ctx.now(), source: .agent)
        let first = !FileManager.default.fileExists(atPath: TaskJournal.url(run: run, stream: .journal, home: ctx.home).path)
        let here = Place(environment: ctx.environment, cwd: ctx.environment["PWD"]), moved = first || last.map(here.moved) ?? false
        guard moved || title != nil || project != nil else { return events }
        let op = TaskEvent.Op.meta(title: title, project: (project ?? (first ? here.cwd : nil)).map(Place.project),
                                   harness: first ? ctx.harness : nil,
                                   host: moved ? here.host : nil, cwd: moved ? here.cwd : nil)
        return [TaskEvent(at: ctx.now(), run: run, source: .agent, op: op)] + events
    }
}
