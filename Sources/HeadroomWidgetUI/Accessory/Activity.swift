import HeadroomKit
import SwiftUI

// What the two Live Activities (the 5-hour session's and a run's) share.

/// Where the system draws a Live Activity. `minimal` is its gauge alone.
public enum ActivityPlace: Sendable {
    /// The Lock Screen and banner (and StandBy, scaled up), and the Watch Smart Stack.
    case lockScreen, watch
    /// The Dynamic Island, expanded.
    case leading, center, trailing, bottom
    /// The Dynamic Island at rest.
    case compactLeading, compactTrailing, minimal
}

/// The tile's neighbors at the top of the Lock Screen: what it's about over a quieter line.
struct ActivityTitle: View {
    var title: String, subtitle: String
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).line(14, .semibold, p.ink).privacySensitive()
            Text(subtitle).line(11, p.muted)
        }
    }
}

/// Time left to `end`: ticking on device, fixed in previews.
public struct Countdown: View {
    var now: Date, end: Date
    public init(now: Date, to end: Date) { self.now = now; self.end = end }
    @Environment(\.staticTimers) private var staticTimers

    public var body: some View {
        if staticTimers {
            let s = max(0, Int(end.timeIntervalSince(now)))
            Text(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
        } else {
            Text(timerInterval: now...max(now, end), countsDown: true, showsHours: true)
        }
    }
}
