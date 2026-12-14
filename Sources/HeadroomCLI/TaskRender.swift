import Foundation
import HeadroomKit

extension TaskNode {
    /// A task an agent can still act on: untagged helper agents left out.
    var isOpenLeaf: Bool { leaf && !state.isTerminal && !TaskPath.isImplicit(id) }
}

extension TaskRun {
    func name(orElse other: String, limit: Int = TaskText.titleLimit) -> String { TaskText.display(bestTitle ?? project ?? other, limit: limit) }

    /// The run's state in the CLI's lowercase, with the app's words (`RunWords`) for your turn,
    /// left and closed.
    var stateWord: String {
        if abandoned { return RunWords.closed.lowercased() }
        switch state {
        case .waiting: return needsInput ? "needs input" : "waiting on \((waitReason ?? .dependency).rawValue)"
        case .stopped where left:
            let word = RunWords.left(at: hasDeclaredTasks ? Int((max(progress.done, progress.estimate) * 100 + 1e-9).rounded(.down)) : nil).lowercased()
            return mustHavesDone ? word + " · " + RunWords.mustHavesDone : word
        case .stopped: return RunWords.yourTurn.lowercased()
        default: return state.rawValue
        }
    }

    /// One line for `wait --run`: title, state, percent.
    var summary: String { "\(name(orElse: id)) · \(stateWord) · \(progress.done.workPercent)" }

    /// The status line's run segment: percent done, running count, and a marker when it needs you.
    func statusSegment(_ style: Style) -> String {
        let mark = needsInput ? " " + style.paint("⏸input", Style.rose) : state == .failed || state == .partial ? " " + style.paint("✗", Style.rose)
            : state == .done ? " ✓" : ""
        return "▤ \(progress.done.workPercent)" + (runningCount > 0 ? " ▶\(runningCount)" : "") + mark
    }
}

/// `headroom tasks`: each run as a header (glyph, title, a done/in-flight/not-started bar,
/// percent, must-haves, ETA, tokens), then its tasks as an indented tree.
struct TaskRender {
    var style: Style
    var now: Date

    func render(_ runs: [TaskRun], live: Bool, all: Bool) -> String {
        var blocks = runs.map { r in
            let width = min(36, r.nodes.map { $0.depth * 2 + TaskText.display($0.title, limit: TaskText.titleLimit).count }.max() ?? 0)
            let earlier = r.finishedEarlier ?? 0
            return (header(r) + r.nodes.map { line($0, width: width, declared: r.hasDeclaredTasks) }
                + (earlier > 0 ? ["  " + style.dim("+ \(earlier) finished earlier")] : [])).joined(separator: "\n")
        }
        if runs.isEmpty {
            blocks = [(all ? "No task runs in the last 7 days." : "No active task runs.") + "\n"
                + style.dim("Agents declare tasks with `headroom task plan`; `headroom task guide` explains how.")]
        }
        return blocks.joined(separator: "\n\n") + (live ? "" : "\n" + style.dim("(Headroom.app isn't running, so only tasks agents reported are shown)"))
    }

    private func header(_ r: TaskRun) -> [String] {
        let (mark, hex) = glyph(r)
        var parts: [String?]
        var title = "\(style.paint(mark, hex)) \(style.bold(r.name(orElse: String(r.id.prefix(8)))))  "
        if r.hasDeclaredTasks || r.nodes.isEmpty {
            title += bar(r.progress, width: 20) + "  "
            parts = [percent(r.progress), r.mustHaves.total > 0 ? "must-haves \(r.mustHaves.done)/\(r.mustHaves.total)" : nil,
                     r.etaSeconds.map { "~\(TimeFormat.compact($0)) left" }]
        } else {
            // Nothing declared: nobody knows how many agents are still to come, so counts, not a percent or an ETA.
            let earlier = r.finishedEarlier ?? 0
            parts = ["\(r.nodes.count(where: \.state.isTerminal) + earlier) of \(r.nodes.count + earlier) agents finished"]
        }
        parts.append(r.tokens > 0 ? "\(NumberFormat.tokens(r.tokens)) tokens" : nil)
        let age = r.updatedAt.age(now)
        let detail = [r.stateWord, r.stale ? "no activity for \(age)" : nil, "updated \(age) ago", r.scopeChanges > 0 ? "scope +\(r.scopeChanges)" : nil]
            + [(r.project, 60), (r.repo, 80), (r.branch, 80), (r.harness, 40)].map { text, limit in text.map { TaskText.display($0, limit: limit) } }
        return [title + joined(parts), "  " + style.dim(joined(detail))] + (r.warning.map { ["  " + style.paint("⚠ " + TaskText.display($0), Style.amber)] } ?? [])
    }

    private func line(_ n: TaskNode, width: Int, declared: Bool) -> String {
        // A failed approach another task took over from: set aside, not a failure.
        let (mark, hex) = n.replacedBy != nil ? ("↷", Style.muted) : glyph(n.state, reason: n.waitReason)
        let title = TaskText.display(n.title, limit: TaskText.titleLimit).pad(width - n.depth * 2)
        let aside = !n.counted || n.state == .skipped || n.state == .cancelled
        var detail = [n.leaf ? n.steps.map { "\($0.done)/\($0.total)" } : nil, n.importance == .normal ? nil : n.importance.rawValue]
        switch n.state {
        case .waiting where n.waitReason == .you: detail += [RunWords.yours.lowercased(), n.waitNote.map { TaskText.display($0) }]
        case .waiting:
            let what = n.waitReason == .input ? "needs input" : "waiting on \((n.waitReason ?? .dependency).rawValue)"
            detail += [style.paint(what, Style.amber), n.waitNote.map { TaskText.display($0) }]
        case .failed:
            let reason = n.failure.map { TaskText.display($0) }
            detail += n.replacedBy.map { ["replaced by \($0)", reason] } ?? [reason.map { style.paint($0, Style.rose) }]
        case .parked: detail.append("parked")
        default: break
        }
        detail += [
            n.stale ? n.lastActivityAt.map { style.paint("stale \($0.age(now))", Style.amber) } : nil,
            // Only where a plan was declared: in a run nobody declared, no agent ever reports an outcome.
            !n.confirmed && declared ? "unconfirmed" : nil,
            n.attempts.retries > 0 ? "retried \(n.attempts.retries)×" : nil,
            n.attempts.active > 1 ? "\(n.attempts.active) agents" : nil,
            n.tokens > 0 ? NumberFormat.tokens(n.tokens) : nil,
            n.state == .waiting || n.state == .failed ? nil : n.note.map { TaskText.display($0) },
        ]
        let details = joined(detail, separator: style.dim(" · "))
        return String(repeating: "  ", count: n.depth + 1) + style.paint(mark, hex) + " " + (aside ? style.dim(title) : title)
            + "  " + bar(n.progress, width: 10) + " " + percent(n.progress).leftPad(4) + (details.isEmpty ? "" : "  " + style.dim("· ") + details)
    }

    private func joined(_ parts: [String?], separator: String = " · ") -> String { parts.compactMap(\.self).joined(separator: separator) }

    /// `42%`, or `42% (~55%)` when tokens suggest more than has been reported done.
    private func percent(_ p: TaskProgress) -> String {
        let done = p.done.workPercent, estimate = p.estimate.workPercent
        return p.estimate > p.done && estimate != done ? done + style.dim(" (~\(estimate))") : done
    }

    /// Done █, in flight ▒, not started ░.
    private func bar(_ p: TaskProgress, width: Int) -> String {
        let done = Int((p.done * Double(width)).rounded()), begun = max(done, min(width, Int(((p.done + p.inFlight) * Double(width)).rounded())))
        return [("█", done, Style.blue), ("▒", begun - done, Style.blue), ("░", max(0, width - begun), Style.muted)]
            .map { cell, count, hex in style.paint(String(repeating: cell, count: count), hex) }.joined()
    }

    private func glyph(_ s: TaskState, reason: TaskWaitReason?) -> (String, UInt32?) {
        switch s {
        case .waiting where reason != .you: ("⏸", reason == .input ? Style.rose : Style.amber)
        case .planned, .waiting: ("○", Style.muted)
        case .running: ("●", Style.blue)
        case .parked: ("◐", Style.muted)
        case .done: ("✓", Style.green)
        case .partial: ("◑", Style.amber)
        case .failed: ("✗", Style.rose)
        case .skipped, .cancelled: ("⊘", Style.muted)
        }
    }

    private func glyph(_ r: TaskRun) -> (String, UInt32?) {
        if r.abandoned { return glyph(.cancelled, reason: nil) }
        // Your turn: calm, the ball is with the user.
        if r.state == .stopped { return r.left ? glyph(.parked, reason: nil) : ("◉", nil) }
        return glyph(TaskState(rawValue: r.state.rawValue)!, reason: r.waitReason)
    }
}
