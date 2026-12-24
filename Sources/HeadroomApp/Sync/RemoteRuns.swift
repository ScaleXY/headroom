import Foundation
import HeadroomKit
import HeadroomSync

/// The other Macs' runs and activity, as this Mac's sync store last imported them.
@MainActor
final class RemoteRuns {
    /// Called when what the other Macs synced changed.
    var onChange: (() -> Void)?

    private var store: SyncStore?
    private(set) var records = OtherMacs()
    private var pending: Task<Void, Never>?

    /// Reads at once: the store already holds what earlier imports brought.
    func start(store: SyncStore) {
        self.store = store
        reload(after: .zero)
    }

    func stop() {
        detach()
        guard !records.isEmpty else { return }
        records = OtherMacs()
        onChange?()
    }

    /// Lets go of the store and keeps showing what it last read: it's being opened again.
    func detach() {
        pending?.cancel(); pending = nil
        store = nil
    }

    /// The store changed (an import, or one of this Mac's own saves), which it does in bursts: read again once it settles.
    func storeChanged() { reload(after: .seconds(3)) }

    /// The other Macs' runs as of `now`, so a Mac going quiet and the one-day window move with
    /// the clock, not only with new records.
    func digests(now: Date) -> [RunDigest] {
        RunMerge.digests(records.devices, now: now, activity: records.runActivity)
    }

    private func reload(after delay: Duration) {
        guard pending == nil, let store else { return }
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            // Cleared before the read, so a change that lands during it is read too.
            self?.pending = nil
            guard let fresh = try? await store.otherMacs(than: DeviceIdentity.deviceID, activitySince: CloudPublisher.firstActivityDay(now: Date())) else { return }
            // Stopped, or started on another store, while reading.
            guard let self, self.store === store, fresh != self.records else { return }
            self.records = fresh
            self.onChange?()
        }
    }
}

extension OtherMacs {
    var aggregates: [HourAggregate] {
        let names = Dictionary(uniqueKeysWithValues: devices.map { ($0.deviceID, $0.payload.name) })
        return activity.flatMap { day in
            day.provider.map { p in day.payload.slots.map { $0.aggregate(provider: p, mac: names[day.deviceID] ?? "Mac") } } ?? []
        }
    }

    func micros(_ provider: Provider, accountKey: String, from: Date, to: Date) -> Int64 {
        let a = ActivitySlot.slot(for: from), b = ActivitySlot.slot(for: to)
        return activity.lazy.filter { $0.provider == provider && $0.accountKey == accountKey }.flatMap(\.payload.slots)
            .reduce(0) { $1.slot >= a && $1.slot < b ? $0 + $1.micros : $0 }
    }
}
