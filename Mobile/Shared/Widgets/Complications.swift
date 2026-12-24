import HeadroomKit
import HeadroomWidgetUI
import SwiftUI
import WidgetKit

// The complications: the same kinds, configuration and views on the iPhone and iPad Lock Screen
// and on Apple Watch faces (where corners are added).

struct SessionComplication: Widget {
    var body: some WidgetConfiguration { complication(.session, .session) }
}

struct WeekComplication: Widget {
    var body: some WidgetConfiguration { complication(.week, .pace) }
}

struct PaceComplication: Widget {
    var body: some WidgetConfiguration { complication(.pace, .pace) }
}

struct BurnComplication: Widget {
    var body: some WidgetConfiguration { complication(.burn, .burn) }
}

@MainActor
private func complication(_ kind: ComplicationKind, _ relevance: Relevance) -> some WidgetConfiguration {
    AppIntentConfiguration(kind: kind.kind, intent: SelectAccountIntent.self, provider: FeedTimeline(relevance: relevance)) {
        ComplicationEntryView(kind: kind, entry: $0)
    }
    .configurationDisplayName(kind.gallery.title)
    .description(kind.gallery.summary)
    .supportedFamilies(kind.shapes.compactMap { families[$0] })
}

private let families: [AccessoryShape: WidgetFamily] = {
    var families: [AccessoryShape: WidgetFamily] = [.circular: .accessoryCircular, .rectangular: .accessoryRectangular, .inline: .accessoryInline]
    #if os(watchOS)
    families[.corner] = .accessoryCorner
    #endif
    return families
}()

private struct ComplicationEntryView: View {
    var kind: ComplicationKind, entry: FeedEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let feed = entry.feed, focus = entry.focus
        let second = feed?.providers.filter { $0.hasReading && $0.isActive != false && $0.key != focus?.key }
            .max { ($0.week?.state.rawValue ?? 0) < ($1.week?.state.rawValue ?? 0) }
        ComplicationView(kind: kind, shape: families.first { $0.value == family }?.key ?? .circular, provider: focus,
                         second: entry.choice.account == nil ? second : nil, generatedAt: focus.flatMap { feed?.heard($0) }, now: entry.date)
            .environment(\.accessoryTint, mode == .fullColor ? .color : .mono)
            .containerBackground(for: .widget) { Color.clear }
            .widgetURL(URL(string: "headroom://account/\(focus?.key ?? "")"))
    }
}
