import Foundation
import HeadroomKit

/// What `headroom task` says back to the agent: one line after every report, and the compact
/// tree `headroom task status` prints. Both are about the caller's run only.
enum TaskEcho {
    /// A running task with no report for this long gets named in the echo.
    static let silence: TimeInterval = 20 * 60

    /// Leaves still open that an agent can act on: running first, then waiting, then planned, each in plan order.
    static func open(_ r: TaskRun) -> [TaskNode] {
        let open = r.nodes.filter(\.isOpenLeaf)
        return open.filter { $0.state == .running } + open.filter { $0.state == .waiting } + open.filter { $0.state != .running && $0.state != .waiting }
    }

    /// Up to three lines: what changed, the run's percent (the fold's best estimate) and what is
    /// open; a nudge about the running task silent longest (over 20 minutes); the room left in the
    /// 5-hour window.
    static func lines(changed: String, touched: [String], run r: TaskRun, ctx: TaskContext) -> [String] {
        let now = ctx.now(), open = open(r)
        let named = open.map { n in
            let state = switch n.state {
            case .running: n.startedAt.map { "running \($0.age(now))" } ?? "running"
            case .waiting: "waiting on \((n.waitReason ?? .dependency).rawValue)"
            default: n.state.rawValue
            }
            return "\(n.id) (\(state))"
        }
        let rest = !open.isEmpty ? " · open: " + named.list(3) { " +\($0) more" } : r.hasDeclaredTasks ? " · nothing open" : ""
        let quiet = open.filter { $0.state == .running && !touched.contains($0.id) && isSilent($0, now: now) }.max { $0.lastActivityAt! > $1.lastActivityAt! }
        let nudge = quiet.map { "\($0.id) has had no report for \($0.lastActivityAt!.age(now)): report its progress, or close it if it's finished." }
        return ["\(changed) · run \(r.progress.estimate.workPercent)\(rest)", nudge, room(r, ctx: ctx)].compactMap(\.self)
    }

    private static func isSilent(_ n: TaskNode, now: Date) -> Bool { n.lastActivityAt.map { now.timeIntervalSince($0) > silence } ?? false }

    /// The limits line for the run's provider, when the app knows it.
    static func room(_ r: TaskRun, ctx: TaskContext) -> String? {
        let harness = r.harness ?? RunResolver.sessions.first { ctx.environment[$0.variable] != nil }?.harness
        guard let p = TaskLimits.provider(named: harness), let s = ctx.snapshot else { return nil }
        return TaskLimits.roomLine(p, providers: s.providers, now: ctx.now())
    }

    // MARK: Status

    /// A run as a compact tree for an agent: a header with the run id, then one line per task,
    /// `name  state  [steps]  [age or note]`, indented by depth. Finished groups are one line.
    /// Nil when nothing was reported to it.
    static func status(_ run: String, titles: Bool = false, ctx: TaskContext) -> [String]? { ctx.fold(ctx.events(run)).map { status($0, titles: titles, now: ctx.now()) } }

    static func status(_ r: TaskRun, titles: Bool = false, now: Date) -> [String] {
        // The job the session is on; earlier ones are done with.
        let tasks = r.jobNodes.filter { !TaskPath.isImplicit($0.id) }, leaves = tasks.filter { $0.leaf && $0.counted }
        func done(_ leaves: [TaskNode]) -> Int { leaves.count { $0.state == .done } }
        let state = r.state == .running ? nil : r.needsInput ? "waiting on input" : r.stateWord
        let head = ["run \(r.id)" + (r.bestTitle ?? r.project == nil ? "" : " \"\(r.name(orElse: "", limit: 60))\""), r.progress.estimate.workPercent,
                    "\(done(leaves)) of \(leaves.count) done", state, r.jobs.map { "job \($0) of this session" }].compactMap(\.self).joined(separator: " · ")
        guard r.hasDeclaredTasks, !tasks.isEmpty else {
            return [head, "No plan declared. For work with 3 or more steps, declare one: headroom task guide explains how."]
        }
        let closed = tasks.filter { !$0.leaf && $0.state.isTerminal }.map(\.id)
        let rows = tasks.filter { n in !closed.contains { $0 != n.id && TaskPath.contains($0, n.id) } }.map { n in
            let under = leaves.filter { TaskPath.contains(n.id, $0.id) }
            let count = n.leaf ? n.steps.map { "\($0.done)/\($0.total)" } : under.isEmpty ? nil : "\(done(under))/\(under.count)"
            let notes: [String?] = switch n.state {
            case .running where n.leaf: [n.startedAt?.age(now), isSilent(n, now: now) ? "no report for \(n.lastActivityAt!.age(now))" : nil]
            case .waiting: [n.waitNote.map { TaskText.display($0, limit: 50) }]
            case .failed: [n.failure.map { TaskText.display($0, limit: 50) }]
            default: []
            }
            let detail = notes.compactMap(\.self)
            let state = n.state != .waiting ? n.state.rawValue : n.waitReason == .you ? "yours" : "waiting:\((n.waitReason ?? .dependency).rawValue)"
            let rest = [count, detail.isEmpty ? nil : detail.joined(separator: ", "), titles ? "\"\(TaskText.display(n.title, limit: TaskText.titleLimit))\"" : nil]
            return (name: String(repeating: "  ", count: max(0, n.depth)) + TaskPath.last(n.id), state: state, rest: rest.compactMap(\.self))
        }
        let nameWidth = min(28, rows.map(\.name.count).max() ?? 0), stateWidth = rows.map(\.state.count).max() ?? 0
        return [head] + rows.map { ([$0.name.pad(nameWidth), $0.rest.isEmpty ? $0.state : $0.state.pad(stateWidth)] + $0.rest).joined(separator: "  ") }
    }
}
