import Foundation
import HeadroomKit

extension DemoRecords {
    /// The Mac's run fixtures with what the second pass on task tracking adds filled in, as the
    /// Mac's fold would fill it: where the time went, a forecast range, how a run sits against its
    /// window, tokens by model and task shares. Runs this doesn't know pass through unchanged.
    public static func detailed(_ r: TaskRun, now: Date) -> TaskRun {
        var r = r
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }
        func time(_ working: Double, asked: Double = 0, limited: Double = 0, idle: Double) {
            r.time = TaskTimeSplit(working: working * 60, waitingInput: asked * 60, waitingLimit: limited * 60, idle: idle * 60)
        }
        switch r.id {
        case "demo-declared":
            time(64, asked: 6, idle: 2)
            (r.etaLowSeconds, r.etaHighSeconds) = (20 * 60, 35 * 60)
            r.limitOutlook = TaskLimitOutlook(provider: .claude, pauseAt: at(30), resumeAt: at(80), finishAt: at(105), tokensNeeded: 1_100_000,
                                              roomTokens: 600_000, share: 0.62)
            let shares = ["schema": 0.16, "api/client": 0.08, "api/routes/cart": 0.1, "api/routes/refunds/partial": 0.05,
                          "api/routes/refunds/webhooks": 0.07,
                          "api/routes/refunds/audit": 0.04, "api/routes/receipts": 0.08, "api/auth": 0.08, "tests": 0.24, "docs": 0.1]
            for i in r.nodes.indices { r.nodes[i].share = shares[r.nodes[i].id] ?? 0 }
        case "demo-limit":
            time(70, limited: 12, idle: 10)
            r.limitOutlook = TaskLimitOutlook(provider: .claude, pauseAt: at(-12), resumeAt: at(36), finishAt: at(70), share: 0.48)
        case "demo-finished": time(40, asked: 9, limited: 4, idle: 3)
        case "demo-failed": time(14, idle: 4)
        default:
            if !r.hasDeclaredTasks, !r.state.isTerminal { r.time = TaskTimeSplit(working: r.updatedAt.timeIntervalSince(r.startedAt) * 0.9) }
        }
        return r
    }
}
