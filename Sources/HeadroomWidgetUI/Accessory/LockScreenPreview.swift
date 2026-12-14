import HeadroomKit
import SwiftUI

/// An iPhone Lock Screen with Headroom's complications and session Live Activity, drawn from a
/// feed. The Mac shows it in Settings → iPhone & Watch; the preview renderer uses it for review.
public struct LockScreenPreview: View {
    var feed: WidgetFeed, now: Date
    public init(feed: WidgetFeed, now: Date) { self.feed = feed; self.now = now }

    public var body: some View {
        let focus = feed.focus, second = feed.providers.first { $0.hasReading && $0.key != focus?.key }
        ZStack {
            LinearGradient([Color(red: 0.10, green: 0.13, blue: 0.31), Color(red: 0.23, green: 0.16, blue: 0.36),
                            Color(red: 0.06, green: 0.18, blue: 0.27)], from: .topLeading, to: .bottomTrailing)
            VStack(spacing: 0) {
                Text(now, format: .dateTime.weekday(.wide).day().month(.wide)).set(15, .semibold, .white.opacity(0.85)).padding(.top, 44)
                Text(now, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: 76, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                HStack(spacing: 10) {
                    ForEach([ComplicationKind.session, .week, .pace], id: \.self) { kind in
                        ComplicationView(kind: kind, shape: kind == .pace ? .rectangular : .circular, provider: focus, second: second,
                                         generatedAt: feed.generatedAt, now: now)
                            .frame(width: kind == .pace ? 150 : 60, height: kind == .pace ? 66 : 60)
                    }
                }
                .foregroundStyle(.white)
                .environment(\.accessoryTint, .mono)
                .padding(.top, 6)
                Spacer()
                if let focus, let state = SessionActivityState.from(focus, generatedAt: feed.generatedAt) {
                    SessionActivityView(.lockScreen, provider: focus.id, label: focus.name, state: state, now: now)
                        .plate(22, .black.opacity(0.42))
                        .padding(.horizontal, 12)
                        .padding(.bottom, 54)
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .environment(\.staticTimers, true)
    }
}
