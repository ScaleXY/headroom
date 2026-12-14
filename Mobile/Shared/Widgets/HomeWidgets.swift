#if os(iOS)
import AppIntents
import HeadroomKit
import HeadroomWidgetUI
import SwiftUI
import WidgetKit

// Home Screen, Today View and StandBy widgets for iPhone and iPad: the Mac's three desktop widgets
// plus Accounts and Activity, each configurable per account.

struct PaceHomeWidget: Widget {
    var body: some WidgetConfiguration { home(.pace, .pace) }
}

struct BurnHomeWidget: Widget {
    var body: some WidgetConfiguration { home(.burn, .burn) }
}

struct SessionHomeWidget: Widget {
    var body: some WidgetConfiguration { home(.session, .session) }
}

struct ActivityHomeWidget: Widget {
    var body: some WidgetConfiguration { home(.activity, .low) }
}

struct AccountsHomeWidget: Widget {
    var body: some WidgetConfiguration { home(.accounts, .low, AccountsWidgetIntent.self) }
}

@MainActor
private func home<Intent: FeedIntent>(_ kind: HeadroomWidgetKind, _ relevance: Relevance,
                                      _ intent: Intent.Type = SelectAccountIntent.self) -> some WidgetConfiguration {
    AppIntentConfiguration(kind: kind.kind, intent: intent, provider: FeedTimeline(relevance: relevance)) { HomeEntryView(kind: kind, entry: $0) }
        .configurationDisplayName(kind.gallery.title)
        .description(kind.gallery.summary)
        .supportedFamilies(kind.families)
        .contentMarginsDisabled()
        // The Mac has its own, fresher, desktop widgets.
        .disfavoredLocations([.iPhoneWidgetsOnMac], for: kind.families)
}

private struct HomeEntryView: View {
    var kind: HeadroomWidgetKind, entry: FeedEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.showsWidgetContainerBackground) private var hasBackground

    var body: some View {
        let account = entry.choice.account
        HeadroomWidgetView(kind: kind, family: family, feed: entry.feed, now: entry.date, account: account,
                           filter: entry.choice.filter, includeInactive: entry.choice.includeInactive, trackButton: trackButton)
            .environment(\.accessoryTint, mode == .fullColor ? .color : .mono)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .containerBackground(for: .widget) {
                // Tinted and clear Home Screens, and StandBy, draw their own background.
                if mode == .fullColor && hasBackground {
                    HeadroomWidgetView.surface(kind: kind, feed: entry.feed, account: account)
                } else {
                    Color.clear
                }
            }
            .widgetURL(URL(string: kind == .activity ? "headroom://activity" : "headroom://account/\(account ?? entry.feed?.focus?.key ?? "")"))
    }

    /// The large 5-hour widget's Track button: starts or stops the Live Activity.
    private var trackButton: AnyView? {
        guard kind == .session, family == .systemLarge, let feed = entry.feed,
              let p = entry.choice.account.flatMap(feed.account) ?? feed.focus(for: .session), p.session?.isIdle == false else { return nil }
        return AnyView(
            Button(intent: TrackSessionIntent(accountID: p.key)) { Label("Track", systemImage: "livephoto").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(.bordered)
                .controlSize(.mini)
        )
    }
}
#endif
