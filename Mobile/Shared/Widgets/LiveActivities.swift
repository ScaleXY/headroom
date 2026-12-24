#if os(iOS)
import ActivityKit
import AppIntents
import HeadroomKit
import HeadroomWidgetUI
import SwiftUI
import WidgetKit

/// The 5-hour session on the Lock Screen, in the Dynamic Island, in StandBy and (through the
/// iPhone) in the Apple Watch Smart Stack.
struct SessionLiveActivity: Widget {
    var body: some WidgetConfiguration {
        liveActivity(SessionActivityAttributes.self, url: { "headroom://account/\($0.accountID)" }, tint: { $0.tone($1.state).text }) { place, about, state in
            SessionActivityView(place, provider: about.provider, label: about.shortLabel, state: state)
        }
    }
}

/// The most pressing live agent run on the Lock Screen, in the Dynamic Island and (through the
/// iPhone) in the Apple Watch Smart Stack. The app starts, updates and ends it as syncs arrive.
struct RunLiveActivity: Widget {
    var body: some WidgetConfiguration {
        liveActivity(RunActivityAttributes.self, url: { _ in "headroom://runs" }, tint: { $0.run($1.hue) }) { place, _, state in
            RunActivityView(place, state: state)
        }
    }
}

/// A Live Activity drawn by one view in every place the system shows it. `tint` colors the Dynamic Island's edge.
@MainActor
private func liveActivity<About: ActivityAttributes, Content: View>(
    _ about: About.Type, url: @escaping (About) -> String, tint: @escaping (Palette, About.ContentState) -> Color,
    @ViewBuilder content: @escaping (ActivityPlace, About, About.ContentState) -> Content
) -> some WidgetConfiguration {
    ActivityConfiguration(for: about) { context in
        BannerView(stale: context.isStale) { content($0, context.attributes, context.state) }
            .activityBackgroundTint(Color.black.opacity(0.55))
            .activitySystemActionForegroundColor(.white)
            .widgetURL(URL(string: url(context.attributes)))
    } dynamicIsland: { context in
        let draw = { content($0, context.attributes, context.state) }
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) { draw(.leading) }
            DynamicIslandExpandedRegion(.trailing) { draw(.trailing) }
            DynamicIslandExpandedRegion(.center) { draw(.center) }
            DynamicIslandExpandedRegion(.bottom) { draw(.bottom) }
        } compactLeading: {
            draw(.compactLeading)
        } compactTrailing: {
            draw(.compactTrailing)
        } minimal: {
            draw(.minimal).square(18)
        }
        .widgetURL(URL(string: url(context.attributes)))
        .keylineTint(tint(Palette(.dark), context.state))
    }
    .supplementalActivityFamilies([.small])
}

/// The Lock Screen layout, or the Watch Smart Stack's when the family is small.
private struct BannerView<Content: View>: View {
    var stale: Bool
    var content: (ActivityPlace) -> Content
    @Environment(\.activityFamily) private var family

    var body: some View {
        if family == .small { content(.watch).padding(8) } else { content(.lockScreen).opacity(stale ? 0.7 : 1) }
    }
}

/// Control Center: start or stop tracking the most urgent account's session.
struct TrackSessionControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.scalexy.headroom.control.track") {
            ControlWidgetButton(action: TrackSessionIntent()) { Label("Track 5-Hour Session", systemImage: "livephoto") }
        }
        .displayName("Track 5-Hour Session")
        .description("Shows the 5-hour session on the Lock Screen, or stops showing it.")
    }
}
#endif
