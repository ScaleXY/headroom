import Foundation
import HeadroomKit

/// How text is colored: ANSI escapes for a terminal and Claude Code's status line, tmux's own style codes, or not at all.
enum Style {
    case plain, ansi, tmux

    init(colors: Bool) { self = colors ? .ansi : .plain }

    func paint(_ s: String, _ hex: UInt32?) -> String {
        guard let hex else { return s }
        return switch self {
        case .plain: s
        case .ansi: "\u{1B}[38;2;\((hex >> 16) & 0xFF);\((hex >> 8) & 0xFF);\(hex & 0xFF)m\(s)\u{1B}[0m"
        case .tmux: "#[fg=#\(String(hex, radix: 16, uppercase: true))]\(s)#[default]"
        }
    }

    func bold(_ s: String) -> String { self == .ansi ? "\u{1B}[1m\(s)\u{1B}[0m" : s }
    func dim(_ s: String) -> String { self == .ansi ? "\u{1B}[2m\(s)\u{1B}[0m" : s }

    static let credit: UInt32 = 0x8CC2FF, muted: UInt32 = 0x8A90A2, blue: UInt32 = 0x6AA8FF, green: UInt32 = 0x5BD68A
    static let amber: UInt32 = 0xFFC248, rose: UInt32 = 0xFF6982
}

extension PacingState {
    var hex: UInt32? { [.plenty: Style.blue, .tight: Style.amber, .veryTight: Style.rose][self] }
}

extension SessionLevel {
    var hex: UInt32? { self == .normal ? nil : self == .amber ? Style.amber : Style.rose }
}

extension WeeklySnapshot {
    /// "🟦🟦🟦⬛⬛"
    var emojiCells: String { (0..<5).map { $0 < cells ? pacingState.emojiCell : PacingState.emptyEmojiCell }.joined() }
}

/// `headroom` summary: one line per provider, then ↳ lines for the verdict, the 5-hour session
/// warning (≥ 75%), blocks, faults and reset credits.
struct Summary {
    var style: Style
    var now: Date
    var calendar = Calendar.current
    var locale = Locale.current

    private func day(_ date: Date) -> String { TimeFormat.shortDayTime(date, now: now, calendar: calendar, locale: locale) }
    private func clock(_ date: Date) -> String { TimeFormat.shortClock(date, calendar: calendar, locale: locale) }

    func render(_ s: Snapshot) -> String {
        let shown = s.providers.sorted { $0.id < $1.id }
        let width = (shown.map(\.id.displayName.count).max() ?? 6) + 2
        var lines = shown.flatMap { p in
            let name = style.bold(p.id.displayName.pad(width))
            return [name + (p.weekly.map(headline) ?? style.dim("no reading yet"))] + notes(p).map { "  ↳ " + $0 }
        }
        if !SnapshotFile.writerIsAlive(s) { lines.append(style.dim("(Headroom isn't running · snapshot \(s.generatedAt.age(now)) old)")) }
        return lines.joined(separator: "\n")
    }

    private func headline(_ w: WeeklySnapshot) -> String {
        "\(w.emojiCells)  \(w.left.percent.leftPad(4)) · renews in \(now.age(w.resetsAt))" + (w.hourglass ? " ⏳" : "")
            + (w.label.map { style.dim(" (\($0))") } ?? "")
    }

    private func notes(_ p: ProviderSnapshot) -> [String] {
        guard let w = p.weekly else { return p.fault.map { [style.paint("⚠ " + $0.message, Style.rose)] } ?? [] }
        var notes = [p.blocked.map { style.paint("⏸ " + blocked($0), Style.rose) }
            ?? "\(style.paint(w.pacingState.word, w.pacingState.hex)) · \(verdict(w))"]
        if let session = p.session, session.sessionLevel < .blocked, let line = sessionLine(session) { notes.append(line) }
        if p.blocked == nil, let lead = p.lead, let label = lead.label {
            // The model in use runs out before the week does.
            notes.append(style.paint("\(label) \(lead.left.percent) left", lead.pacingState.hex) + " · " + lead.verdict.primary.withoutPeriods)
        }
        for cap in p.caps where cap.used >= 1 && !(p.blocked?.by == "model_cap" && p.blocked?.detail == cap.label) {
            notes.append(style.paint("\(cap.label) limit reached" + (cap.resetsAt.map { " · resets \(day($0))" } ?? ""), Style.rose))
        }
        if let c = p.credits, c.available > 0 {
            if c.expiringSoon > 0, let expiry = c.nextExpiry {
                // Older snapshots lack the per-expiry count; fall back to the 7-day total.
                let n = min(c.nextExpiryCount ?? c.expiringSoon, c.expiringSoon)
                notes.append(style.paint("⏳ \(n) \(n == 1 ? "reset credit lapses" : "reset credits lapse") in \(now.age(expiry))", Style.credit))
            } else {
                notes.append(style.dim("\(c.available) reset credit\(c.available == 1 ? "" : "s") available"))
            }
        }
        if let f = p.fault { notes.append(style.paint("⚠ " + f.message + (p.readingAt.map { " · reading \($0.age(now)) old" } ?? ""), Style.rose)) }
        return notes
    }

    /// The 5-hour session: a warning from the user's threshold, a heads-up when the recent pace
    /// runs it out before the reset, and a quiet line otherwise. Nothing while no session runs.
    func sessionLine(_ s: SessionSnapshot) -> String? {
        if s.outlook == "idle" { return nil }
        let left = "5-hour session \(s.left.percent) left"
        let resets = s.resetsAt.map { " · resets \(clock($0))" } ?? ""
        let runsOut = s.runsOutAt.map { out in " · runs out ~\(clock(out))" + (s.resetsAt.map { ", \(out.age($0)) early" } ?? "") }
        if s.sessionLevel >= .amber { return style.paint("⚠ \(left)\(resets)\(runsOut ?? "")", s.sessionLevel.hex) }
        if let runsOut { return style.paint(left + runsOut, Style.amber) }
        guard s.outlook != nil else { return nil } // older apps: only the warning, as before
        return style.dim(left + resets + (s.leftAtReset.map { $0 >= 0.01 ? " · ~\($0.percent) spare at this rate" : "" } ?? ""))
    }

    private func verdict(_ w: WeeklySnapshot) -> String {
        if w.left <= 0 { return "limit reached · back \(day(w.resetsAt))" }
        if let out = w.runsOutAt, out < w.resetsAt { return "runs out \(day(out)), \(out.age(w.resetsAt)) early" }
        switch w.pacingState {
        case .plenty: return w.unusedAtReset.flatMap { $0 >= 0.005 ? "\($0.percent) renews unused at this rate" : nil } ?? "spend it before it renews"
        case .onPace: return "lasts to renewal at this rate"
        case .tight, .veryTight: return w.verdict.primary.prefix(1).lowercased() + String(w.verdict.primary.dropFirst()).withoutPeriods
        }
    }

    private func blocked(_ b: BlockedSnapshot) -> String {
        let what = switch b.by {
        case "session": "5-hour limit reached"
        case "weekly": "weekly limit reached"
        case "model_cap": "\(b.detail ?? "model") limit reached"
        default: b.detail ?? "service outage"
        }
        return what + (b.until.map { " · back \(day($0)) (\(now.age($0)))" } ?? "")
    }
}

extension String {
    /// A verdict's sentence, to stand inside a line.
    fileprivate var withoutPeriods: String { trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
}

/// `headroom statusline`: one short line for prompts, tmux, SketchyBar or Claude Code.
enum StatusLine {
    static let formats: [String: Style] = ["claude": .ansi, "tmux": .tmux, "sketchybar": .plain, "plain": .plain]

    static func run(_ args: [String], ctx: TaskContext) -> Int32 {
        guard let s = ctx.snapshot else {
            ctx.output("Headroom: no data")
            return .noData
        }
        let format = args.value(of: "--format").flatMap { formats[$0] } ?? .ansi
        // Status lines are read through pipes (Claude Code, tmux), so only NO_COLOR turns colors off.
        let style = ctx.environment["NO_COLOR"]?.nonEmpty == nil ? format : .plain
        var line = render(s, only: args.value(of: "--provider").flatMap(Provider.init(rawValue:)), style: style, now: ctx.now())
        // Claude Code pipes its session JSON in; its `session_id` names the run when nothing else does.
        let session = format == .ansi ? ctx.input.readObject()?.text("session_id") : nil
        if let id = ctx.run(args.value(of: "--run"), payload: session), let r = ctx.runs(only: id).runs.first, !r.nodes.isEmpty, r.isActive(now: ctx.now()) {
            line += "  " + r.statusSegment(style)
        }
        ctx.output(line)
        return .ok
    }

    static func render(_ s: Snapshot, only: Provider?, style: Style, now: Date) -> String {
        var parts = s.providers.filter { only == nil || only == $0.id }.sorted { $0.id < $1.id }.compactMap { p -> String? in
            let fault = p.fault == nil ? "" : " ⚠"
            guard let w = p.weekly else { return p.fault.map { _ in p.id.displayName + fault } }
            var mark = w.hourglass ? " ⏳" : ""
            if let b = p.blocked {
                mark = " " + style.paint("⏸" + (b.until.map(now.age) ?? ""), Style.rose)
            } else if let session = p.session, session.sessionLevel >= .amber, let reset = session.resetsAt {
                mark = " " + style.paint("⏱" + now.age(reset), session.sessionLevel.hex)
            }
            return "\(p.id.displayName) \(w.emojiCells) \(w.left.percent)\(mark)\(fault)"
        }
        if !SnapshotFile.writerIsAlive(s), now.timeIntervalSince(s.generatedAt) > 3600 { parts.append("(stale)") }
        return parts.isEmpty ? "Headroom: no data" : parts.joined(separator: "  ")
    }
}
