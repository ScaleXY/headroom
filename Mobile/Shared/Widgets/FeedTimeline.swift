import AppIntents
import HeadroomKit
import HeadroomWidgetUI
import SwiftUI
import WidgetKit

/// One moment of a widget: the feed as the app last left it, drawn as of `date`.
struct FeedEntry: TimelineEntry {
    let date: Date
    let feed: WidgetFeed?
    var choice = WidgetChoice()
    var relevance: TimelineEntryRelevance?

    /// The configured account, or the most urgent.
    var focus: WidgetProvider? { choice.account.flatMap { feed?.account($0) } ?? feed?.focus }
}

/// What a widget is configured to show.
struct WidgetChoice: Sendable {
    /// `WidgetProvider.key`, nil for the most urgent.
    var account: String?
    var filter = AccountsFilter.all
    var includeInactive = false
}

protocol FeedIntent: WidgetConfigurationIntent {
    var choice: WidgetChoice { get }
    /// What the widget gallery shows until the app has left a feed.
    static var sample: WidgetSamples.Scenario { get }
    static var recommended: [AppIntentRecommendation<Self>] { get }
}

extension SelectAccountIntent: FeedIntent {
    var choice: WidgetChoice { WidgetChoice(account: account?.id) }
    static var sample: WidgetSamples.Scenario { .busy }
    static var recommended: [AppIntentRecommendation<Self>] { [AppIntentRecommendation(intent: Self(), description: "Most urgent account")] }
}

extension AccountsWidgetIntent: FeedIntent {
    var choice: WidgetChoice { WidgetChoice(filter: AccountsFilter(rawValue: provider.rawValue) ?? .all, includeInactive: includeInactive) }
    static var sample: WidgetSamples.Scenario { .both }
    static var recommended: [AppIntentRecommendation<Self>] { [] }
}

/// Timelines that stay right between syncs: an entry every two minutes for half an hour, plus one
/// at each moment something visibly changes on its own (a reset, a forecast run-out, going stale),
/// so a 5-hour widget says "Back" at the reset even if the Mac is asleep.
struct FeedTimeline<Intent: FeedIntent>: AppIntentTimelineProvider {
    var relevance: Relevance

    func placeholder(in context: Context) -> FeedEntry { FeedEntry(date: Date(), feed: WidgetSamples.feed(Intent.sample)) }

    /// The gallery previews the user's own feed when there is one.
    func snapshot(for configuration: Intent, in context: Context) async -> FeedEntry {
        FeedEntry(date: Date(), feed: FeedFile.read() ?? (context.isPreview ? WidgetSamples.feed(.busy) : nil), choice: configuration.choice)
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<FeedEntry> {
        let now = Date(), end = now + 30 * 60, feed = FeedFile.read()
        var dates = Set(stride(from: now, to: end, by: 120))
        if let feed {
            let marks = [feed.generatedAt + 20 * 60, feed.generatedAt + 6 * 3600]
                + feed.providers.flatMap { [$0.session?.resetsAt, $0.session?.runsOutAt, $0.week?.resetsAt, $0.blockedUntil].compactMap { $0 } }
            dates.formUnion(marks.filter { $0 > now && $0 < end })
        }
        let entries = dates.sorted().map { date in
            var entry = FeedEntry(date: date, feed: feed, choice: configuration.choice)
            entry.relevance = relevance.of(entry.focus, date)
            return entry
        }
        return Timeline(entries: entries, policy: .after(end))
    }

    func recommendations() -> [AppIntentRecommendation<Intent>] { Intent.recommended }
}

/// What raises a widget in a Smart Stack.
enum Relevance: Sendable {
    /// The session, when it warns or a reset is near.
    case session
    case pace, burn, low

    func of(_ p: WidgetProvider?, _ date: Date) -> TimelineEntryRelevance {
        switch self {
        case .session:
            guard let s = p?.session, let left = s.resetsAt?.timeIntervalSince(date), left > 0, !s.isIdle else { return .init(score: 0) }
            return s.level >= .amber ? .init(score: 90, duration: left) : left < 30 * 60 ? .init(score: 50, duration: left) : .init(score: 10)
        case .pace: return .init(score: p?.week.map { $0.state >= .tight || $0.hourglass ? 60 : 10 } ?? 0)
        case .burn: return .init(score: max(p?.session?.burn.ratio ?? 0, p?.week?.burn.ratio ?? 0) >= 1.6 ? 70 : 10)
        case .low: return .init(score: 5)
        }
    }
}
