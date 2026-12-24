import Foundation
import HeadroomKit

/// `headroom wait`: blocks while a limit is at 100% or a major outage is active, or with `--run`
/// until a run finishes. Zero CPU while waiting.
enum WaitCommand {
    static func run(_ args: [String], ctx: TaskContext) -> Int32 {
        ctx.command("wait") { () throws(Failure) in
            try args.contains { $0 == "--run" || $0.hasPrefix("--run=") } ? waitForRun(args, ctx: ctx) : waitForCapacity(args, ctx: ctx)
        }
    }

    /// Wakes on snapshot changes or at the reset time.
    private static func waitForCapacity(_ args: [String], ctx: TaskContext) throws(Failure) -> Int32 {
        let which = args.value(of: "--provider") ?? "any", only = Provider(rawValue: which), json = args.contains("--json")
        let timeout = try timeout(args.value(of: "--timeout"))
        guard which == "any" || only != nil else { throw Failure("--provider must be claude, codex, gemini or any") }
        let deadline = ctx.now().addingTimeInterval(timeout)
        var announced = false
        while true {
            guard let s = ctx.snapshot else {
                ctx.output(json ? #"{"blocked_by":null,"until":null,"error":"no_snapshot"}"# : "No Headroom data yet. Open Headroom.app.")
                return .noData
            }
            let candidates = s.providers.filter { only == nil || $0.id == only }
            let blocks = candidates.compactMap { p in p.blocked.map { (provider: p.id, block: $0) } }
            // `any`: capacity is back as soon as one provider is unblocked.
            guard let (provider, b) = blocks.min(by: { $0.block.until ?? .distantFuture < $1.block.until ?? .distantFuture }),
                  only != nil || blocks.count == candidates.count else {
                if json != announced { ctx.output(json ? #"{"blocked_by":null,"until":null}"# : "▶ capacity is back") }
                return .ok
            }
            let now = ctx.now()
            if !announced {
                announced = true
                if json {
                    let until = b.until.map { "\"\(ISO8601DateFormatter.headroomString($0))\"" } ?? "null"
                    ctx.output("{\"provider\":\"\(provider.rawValue)\",\"blocked_by\":\"\(b.by)\",\"until\":\(until)}")
                } else {
                    ctx.output(ctx.style.dim("⏸ waiting on " + description(b, provider: provider, now: now)))
                }
            }
            let left = deadline.timeIntervalSince(now)
            if left <= 0 { return .timeout }
            ctx.waitForSnapshot(after: s.generatedAt, timeout: max(1, min(left, b.until.map { $0.timeIntervalSince(now) + 2 } ?? left)))
        }
    }

    /// Until the run finishes, or with `--until attention` also until it needs a person or stops.
    private static func waitForRun(_ args: [String], ctx: TaskContext) throws(Failure) -> Int32 {
        let a = try Args(args, valued: ["run", "until", "timeout"], flags: ["json"]), json = a.has("json")
        guard let run = a["run"].flatMap(TaskRunID.sanitize) else { throw Failure("--run needs a run id") }
        let until = a["until"] ?? "done"
        guard ["done", "attention"].contains(until) else { throw Failure("--until must be done or attention") }
        let deadline = ctx.now().addingTimeInterval(try timeout(a["timeout"]))
        var announced = json
        while true {
            let r = ctx.runs(only: run).runs.first, left = deadline.timeIntervalSince(ctx.now())
            let met = r.map { $0.state.isTerminal || until == "attention" && ($0.state == .stopped || $0.needsInput) } ?? false
            if !met, !announced {
                announced = true
                let name = r?.name(orElse: run, limit: 80) ?? run
                ctx.output(ctx.style.dim("⏸ waiting on run \(name)" + (until == "attention" ? " (until it needs you)" : "")))
            }
            guard met || left <= 0 else {
                ctx.waitForTasks([run], timeout: left)
                continue
            }
            if json {
                var answer: [String: Any] = ["run": run, "state": r?.state.rawValue ?? NSNull(),
                                             "wait_reason": r?.waitReason?.rawValue ?? NSNull(), "timed_out": !met]
                answer["done"] = r?.progress.done
                ctx.output(jsonText(answer) ?? "{}")
            } else {
                ctx.output((met ? "▶ " : "⏱ timed out · ") + (r?.summary ?? "no events for run \(run)"))
            }
            return met ? .ok : .timeout
        }
    }

    static func description(_ b: BlockedSnapshot, provider: Provider, now: Date) -> String {
        let what = switch b.by {
        case "session": "the 5-hour session"
        case "weekly": "the weekly limit"
        case "model_cap": "the \(b.detail ?? "model") limit"
        default: "an outage"
        }
        guard let until = b.until else { return "\(provider.displayName): \(what)" }
        return "\(what) · \(TimeFormat.shortClock(until, calendar: .current, locale: .current)) (\(now.age(until)))"
    }

    private static func timeout(_ flag: String?) throws(Failure) -> TimeInterval {
        guard let seconds = parseDuration(flag ?? "6h") else { throw Failure("bad --timeout (use e.g. 90s, 45m, 6h, 2d)") }
        return seconds
    }

    /// "90s", "45m", "6h", "2d", or plain seconds. Nil for `inf` and `nan` (`Double` reads both);
    /// capped at about 30 years, which the kqueue timeouts can hold.
    static func parseDuration(_ s: String) -> TimeInterval? {
        let units: [Character: Double] = ["s": 1, "m": 60, "h": 3600, "d": 86400]
        let unit = s.last.flatMap { units[$0] }
        guard let n = Double(unit == nil ? s : String(s.dropLast())), (n * (unit ?? 1)).isFinite else { return nil }
        return min(n * (unit ?? 1), 1e9)
    }
}
