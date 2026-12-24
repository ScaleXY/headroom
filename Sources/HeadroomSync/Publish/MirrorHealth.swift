import Foundation

/// Whether what a Mac saved has reached iCloud. A save only changes the store on disk; Core Data
/// exports it later, in the background, and tells how each export ended.
///
/// An export can also never come. It runs as a system activity that must finish within half an hour;
/// one cut off by sleep or a lost network is suspended, and from then on macOS takes every new export
/// for the one it believes is still running. Only opening the store again gets past it, so
/// this says when that's due.
public struct MirrorHealth: Sendable {
    public enum Problem: Sendable, Hashable {
        /// Core Data tries again by itself: no network, or iCloud is busy.
        case unreachable
        case storageFull
        case signedOut
        case other
    }

    /// An export takes seconds. After this long without one, something is wrong.
    public static let patience: TimeInterval = 90
    /// The store is opened again at most this often while nothing gets through.
    public static let longestPatience: TimeInterval = 3600

    /// When everything saved until then had reached iCloud.
    public private(set) var lastExport: Date?
    public private(set) var lastImport: Date?
    /// Why the last export failed.
    public private(set) var problem: Problem?
    /// The first and the last save no export has carried yet.
    private var unsent: (first: Date, last: Date)?
    private var wokeAt = Date.distantPast
    private var reopenedAt = Date.distantPast
    private var reopenings = 0

    public init() {}

    public var isSent: Bool { unsent == nil }

    /// Something is about to be saved. Noted before the save: the export it starts must count.
    public mutating func willSave(at now: Date) {
        // A save before the first one means the clock was set back.
        unsent = unsent.flatMap { now < $0.first ? nil : ($0.first, now) } ?? (now, now)
    }

    /// An export ended. It carries every save from before it started.
    public mutating func exportEnded(started: Date, at end: Date) {
        problem = nil
        reopenings = 0
        lastExport = end
        if let saves = unsent { unsent = saves.last <= started ? nil : (max(saves.first, started), saves.last) }
    }

    public mutating func exportFailed(_ reason: Problem) { problem = reason }

    public mutating func importEnded(at end: Date) { lastImport = end }

    /// Asleep, nothing could be sent: the wait starts over.
    public mutating func woke(at now: Date) { wokeAt = now }

    /// Sync starts, or the network is back: how long the last tries took no longer counts.
    public mutating func startOver(at now: Date) {
        wokeAt = now
        reopenings = 0
    }

    public mutating func reopened(at now: Date) {
        reopenedAt = now
        reopenings += 1
    }

    /// Something saved has been waiting for longer than an export takes.
    public func isLate(now: Date) -> Bool {
        unsent.map { now.timeIntervalSince(max($0.first, wokeAt)) >= Self.patience } ?? false
    }

    /// How long until the store should be opened again if nothing gets through by then, twice as
    /// long after each try. Nil while everything is sent.
    public func reopenDue(now: Date) -> TimeInterval? {
        guard let unsent else { return nil }
        let patience = min(Self.patience * pow(2, Double(min(reopenings, 10))), Self.longestPatience)
        return patience - now.timeIntervalSince(max(unsent.first, wokeAt, reopenedAt))
    }
}

extension Date {
    /// How long ago this was. Forever when it's still to come: the clock was set back, and what
    /// waits for it to pass would wait that long too.
    public func age(at now: Date) -> TimeInterval { self > now ? .infinity : now.timeIntervalSince(self) }
}
