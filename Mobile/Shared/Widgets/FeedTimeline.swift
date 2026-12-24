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

/// Timelines that stay right between syncs (`WidgetFeed.moments`): each entry draws the feed as it
/// stands by then, so a 5-hour widget is ready again at the reset even if the Mac is asleep.
struct FeedTimeline<Intent: FeedIntent>: AppIntentTimelineProvider {
    var relevance: Relevance

    func placeholder(in context: Context) -> FeedEntry { FeedEntry(date: Date(), feed: WidgetSamples.feed(Intent.sample)) }

    /// The gallery previews the user's own feed when there is one.
    func snapshot(for configuration: Intent, in context: Context) async -> FeedEntry {
        FeedEntry(date: Date(), feed: FeedFile.read()?.asOf(Date()) ?? (context.isPreview ? WidgetSamples.feed(.busy) : nil), choice: configuration.choice)
    }

    func timeline(for configuration: Intent, in context: Context) async -> Timeline<FeedEntry> {
        let now = Date()
        // Nothing yet, or not readable (the device hasn't been unlocked since it started): look again soon.
        guard let feed = FeedFile.read() else {
            return Timeline(entries: [FeedEntry(date: now, feed: nil, choice: configuration.choice)], policy: .after(now + 15 * 60))
        }
        let entries = feed.moments(from: now).map { date in
            var entry = FeedEntry(date: date, feed: feed.asOf(date), choice: configuration.choice)
            entry.relevance = relevance.of(entry.focus, date)
            return entry
        }
        return Timeline(entries: entries, policy: .after(now + WidgetFeed.timelineLength))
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
