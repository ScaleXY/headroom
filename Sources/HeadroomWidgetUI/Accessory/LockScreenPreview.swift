import HeadroomKit
import SwiftUI

/// An iPhone Lock Screen with Headroom's complications and session Live Activity, drawn from a
/// feed. The Mac shows it in Settings → iPhone & Watch; the preview renderer uses it for review.
public struct LockScreenPreview: View {
    var feed: WidgetFeed, now: Date
    public init(feed: WidgetFeed, now: Date) { self.feed = feed; self.now = now }

    public static let wallpaper = [rgb(0.10, 0.13, 0.31), rgb(0.23, 0.16, 0.36), rgb(0.06, 0.18, 0.27)]

    public var body: some View {
        let focus = feed.focus, second = feed.providers.first { $0.hasReading && $0.key != focus?.key }
        ZStack {
            LinearGradient(Self.wallpaper, from: .topLeading, to: .bottomTrailing)
            VStack(spacing: 0) {
                Text(now, format: .dateTime.weekday(.wide).day().month(.wide)).set(15, .semibold, .white.opacity(0.85)).padding(.top, 44)
                Text(now, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: 76, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.92))
                // Laid out at an iPhone's sizes and scaled to this one's width, so each keeps the margins it has on the phone.
                HStack(spacing: 12) {
                    ForEach([ComplicationKind.session, .week, .pace], id: \.self) { kind in
                        ComplicationView(kind: kind, shape: kind == .pace ? .rectangular : .circular, provider: focus, second: second,
                                         generatedAt: feed.generatedAt, now: now)
                            .frame(width: kind == .pace ? 160 : 72, height: 72)
                    }
                }
                .foregroundStyle(.white)
                .environment(\.accessoryTint, .mono)
                .scaleEffect(0.8)
                .frame(width: 262, height: 58)
                .padding(.top, 8)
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
