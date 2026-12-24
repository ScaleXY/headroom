import Foundation
import HeadroomKit

/// Leaves the feed in the App Group for this device's widgets and complications.
public struct FeedOutbox {
    private var last: Data?
    public init() {}

    /// Writes `feed`, and says whether there's anything new for a widget to draw, and whether it could be left
    /// for one (there's no App Group to write to in a build without it). New goes by what the feed shows, not
    /// when it was built: `generatedAt` moves with every read, and each reload spends a budget.
    public mutating func write(_ feed: WidgetFeed) -> (new: Bool, written: Bool) {
        var body = feed
        body.generatedAt = .distantPast
        guard let encoded = try? SnapshotFile.encoder().encode(body), encoded != last else { return (false, false) }
        last = encoded
        var previous: Data?
        return (true, FeedFile.write(feed, previous: &previous))
    }
}
