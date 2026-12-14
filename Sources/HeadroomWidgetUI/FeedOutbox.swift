import Foundation
import HeadroomKit

/// Leaves the feed in the App Group for this device's widgets and complications.
public struct FeedOutbox {
    private var last: Data?
    public init() {}

    /// Writes `feed`, and says whether there's anything new for a widget to draw. That goes by what it
    /// shows, not when it was built: `generatedAt` moves with every read, and each reload spends a budget.
    public mutating func write(_ feed: WidgetFeed) -> Bool {
        var body = feed
        body.generatedAt = .distantPast
        guard let encoded = try? SnapshotFile.encoder().encode(body), encoded != last else { return false }
        last = encoded
        var previous: Data?
        return FeedFile.write(feed, previous: &previous)
    }
}
