import HeadroomKit
import SwiftUI
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

/// The run Live Activity: one at a time, for the most pressing live run.
public struct RunActivityAttributes: ActivityAttributes {
    public typealias ContentState = RunActivityState
    /// `RunDigest.id`: the Mac's device ID and the run's hashed ID.
    public var runID: String

    public init(runID: String) { self.runID = runID }
}
#endif

/// What the run Live Activity shows: the most pressing live run on any Mac. Small (well under
/// ActivityKit's 4 KB), and the finish is a fixed time, so it stays right between updates. Fields
/// added later are optional, so an activity started by an older build still decodes.
public struct RunActivityState: Codable, Hashable, Sendable {
    /// The run's title, or what ran it ("Claude Code session") when the Mac doesn't share names.
    public var title: String
    /// "Needs your input", "Running", "Mac last seen 2h ago".
    public var stateText: String
    var mark: RunMark
    public var hue: RunHue
    var provider: Provider?
    /// "42%", or "7/9" agents for a run with nothing declared.
    var figure: String
    /// Done and in-flight shares: the declared plan's, or finished and running agents over all
    /// agents seen for an observed run.
    var done: Double?
    var inFlight: Double?
    /// "5 of 11 tasks · 3 running", "7 of 9 agents finished", or the counts line.
    var detail: String?
    /// When it should finish at the recent rate.
    var finishAt: Date?
    /// Under the title: the Mac, or the harness when the title already names the Mac.
    var subtitle: String
    var updatedAt: Date
    /// Not finished, and its Mac still heard from.
    var live: Bool
    /// The task map, when the run has a plan (at most 24 blocks).
    var blocks: [RunMapBlock]?
    /// The forecast as a range of clock times.
    var finishLow: Date?
    var finishHigh: Date?
    /// The first line of the question it waits on, when the Mac shares the wording.
    var question: String?

    /// The Live Activity's words for a synced run, from the same presenter as the card. An
    /// observed run's ring and bar show finished agents over all agents seen.
    public static func from(_ d: RunDigest, presenter: RunsPresenter) -> RunActivityState {
        let card = presenter.card(d), declared = d.hasDeclaredTasks || d.mirrored, agents = d.counts.total
        func share(_ plan: Double, _ count: Int) -> Double? { declared ? plan : agents > 0 ? Double(count) / Double(agents) : nil }
        return RunActivityState(
            title: card.title, stateText: card.stateText, mark: RunMark(card.glyph), hue: card.hue,
            provider: card.provider, figure: declared ? card.headline : presenter.shortFigure(d),
            done: share(d.progress.done, d.counts.finished), inFlight: share(d.progress.inFlight, d.counts.running),
            detail: declared ? card.counts ?? (agents > 0 ? d.counts.line : nil) : card.headline,
            finishAt: d.finishAt ?? d.etaSeconds.map { d.updatedAt.addingTimeInterval($0) },
            subtitle: presenter.source(d), updatedAt: d.updatedAt, live: d.isLive,
            blocks: card.segments.isEmpty ? nil : card.segments.map { RunMapBlock($0) }, finishLow: d.finishLow, finishHigh: d.finishHigh,
            question: d.needsInput ? d.question?.text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(120)) } : nil)
    }

    /// "~2:10 PM", or "2:05–2:20 PM" while the forecast is a wide range; nil once it's passed.
    func finishText(_ copy: Copy) -> String? {
        guard live else { return nil }
        guard let lo = finishLow, let hi = finishHigh, hi > copy.now else {
            return finishAt.flatMap { $0 > copy.now ? "~" + copy.when($0) : nil }
        }
        let a = copy.when(max(lo, copy.now)), b = copy.when(hi)
        if a == b { return "~" + a }
        // "2:05 PM–2:20 PM" reads as "2:05–2:20 PM".
        let suffix = b.split(separator: " ").last.map(String.init) ?? ""
        let shared = !suffix.isEmpty && a.hasSuffix(" " + suffix) && !suffix.contains(":")
        return (shared ? String(a.dropLast(suffix.count + 1)) : a) + "–" + b
    }
}

/// A run's Live Activity in each of its places. All of them are dark.
public struct RunActivityView: View {
    var place: ActivityPlace, state: RunActivityState, now: Date
    public init(_ place: ActivityPlace, state: RunActivityState, now: Date = Date()) { self.place = place; self.state = state; self.now = now }

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    private let p = Palette(.dark)
    private var copy: Copy { Copy(now: now, calendar: calendar, locale: locale) }
    private var color: Color { p.run(state.hue) }
    /// The state's color where it asks for a look, plain otherwise.
    private func figureColor(_ plain: Color) -> Color { state.hue == .alert || state.hue == .warn ? color : plain }

    public var body: some View {
        content.environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch place {
        case .lockScreen: lockScreen
        case .watch:
            HStack(spacing: 8) {
                ring(4).square(36)
                Column(0) {
                    Text(state.figure).set(.number(17), .white)
                    Text(state.stateText).line(11, p.run(state.hue == .neutral ? .quiet : state.hue))
                }
            }
        case .leading:
            HStack(spacing: 6) {
                ring(3).square(28)
                Text(state.figure).font(.number(17))
            }
        case .center: Text(state.title).font(.fixed(13, .semibold)).lineLimit(1)
        case .trailing:
            // The state as a tinted capsule with a dot.
            let strong = state.hue != .neutral
            HStack(spacing: 5) {
                Circle().fill(color).square(6)
                Text(state.stateText).line(11, .semibold, color)
            }
            .padding(.leading, 7).padding(.trailing, 8).padding(.vertical, 3)
            .plate(Capsule(), color.opacity(strong ? 0.13 : 0.08), edge: color.opacity(strong ? 0.32 : 0.18))
            .frame(maxWidth: 150, alignment: .trailing)
        case .bottom:
            // The question's first line when there is one, then the map or bar, the counts and the finish.
            Column(6) {
                question
                progress(7)
                HStack(spacing: 8) {
                    Text(state.detail ?? state.subtitle).line(.number(12, .medium), p.muted)
                    Spacer(minLength: 4)
                    if let finish = state.finishText(copy) { Text("Done \(finish)").line(.number(11), p.muted) }
                }
            }
        case .compactLeading: state.mark.drawn(color, 16)
        case .compactTrailing: Text(state.figure).line(.number(14), figureColor(.white)).frame(maxWidth: 64)
        case .minimal: ring(2.5)
        }
    }

    /// Done so far (finished agents for a run with no plan), tinted by the state.
    private func ring(_ width: CGFloat) -> some View {
        ZStack {
            p.ring(state.done ?? 0, Tone(top: color, bottom: color, glow: .clear, text: color), width: width)
            state.mark.drawn(color, 9)
        }
    }

    /// The plan as a task map, or the bar when there is no map.
    @ViewBuilder
    private func progress(_ height: CGFloat) -> some View {
        if let blocks = state.blocks, !blocks.isEmpty {
            p.taskMap(blocks, height: height)
        } else if let done = state.done {
            p.progress(done, inFlight: state.inFlight ?? 0, height: height)
        }
    }

    /// The question's first line, in the needs-you rose.
    @ViewBuilder
    private var question: some View {
        if let text = state.question {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Icon("questionmark.bubble.fill", .fixed(11, .semibold), p.rose)
                Text(text).line(12, p.ink).privacySensitive()
            }
        }
    }

    /// Laid out as the 5-hour session's Live Activity is: the tile and title, the big figure top
    /// right with its caps (the finish time, else the percent), the map with the figure beside it,
    /// a status line (the question, else the state) with the counts on the right, then when it
    /// was updated.
    private var lockScreen: some View {
        let finish = state.finishAt.flatMap { $0 > now && state.live ? copy.when($0) : nil }
        return Column(10) {
            HStack(spacing: 8) {
                if let provider = state.provider { p.tile(provider, 22) } else { state.mark.drawn(color, 16) }
                ActivityTitle(title: state.title, subtitle: state.subtitle)
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(finish ?? state.figure).line(.number(24), figureColor(p.ink)).minimumScaleFactor(0.7)
                    p.caps(finish != nil ? "done by" : state.blocks == nil && state.done == nil ? "finished" : "done")
                }
            }
            HStack(spacing: 10) {
                progress(11)
                if finish != nil { Text(state.figure).set(.number(15), p.ink).frame(width: 48, alignment: .trailing) }
            }
            HStack(spacing: 6) {
                if state.question != nil {
                    question
                } else {
                    state.mark.drawn(color, 10)
                    Text(state.stateText).line(12, state.hue == .neutral || state.hue == .quiet ? p.muted : color)
                }
                Spacer(minLength: 4)
                if let detail = state.detail { Text(detail).line(.number(11), p.muted) }
            }
            HStack(spacing: 0) {
                RunUpdatedText(updatedAt: state.updatedAt, now: now)
                Text(" · " + state.subtitle).lineLimit(1)
            }
            .font(.fixed(10, .medium)).foregroundStyle(p.muted2)
        }
        .padding(14)
    }
}

/// "Updated 4 min ago", ticking on its own between updates (fixed in rendered previews).
private struct RunUpdatedText: View {
    var updatedAt: Date, now: Date
    @Environment(\.staticTimers) private var staticTimers

    var body: some View {
        if staticTimers {
            Text("Updated \(Copy(now: now).ago(updatedAt))")
        } else {
            Text("Updated \(Text(.currentDate, format: .reference(to: updatedAt, allowedFields: [.minute, .hour, .day], maxFieldCount: 1)))")
        }
    }
}
