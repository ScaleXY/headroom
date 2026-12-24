import Foundation
import HeadroomKit

/// One deduplicated event's stored contribution. The ledger keeps every event in the retention
/// window, so dedupe is exact and a pricing change can reprice history.
struct Contribution: Sendable, Hashable {
    var keyHash: UInt64
    var provider: Provider
    var slot: Int32
    var model: UInt16
    var project: UInt16
    var file: UInt32
    var timestamp: Double
    var tokens: TokenCounts
    var speed: Speed
    var cost: Cost

    var totals: UsageTotals { UsageTotals(tokens: tokens, cost: cost, unpricedTokens: cost.priced ? 0 : tokens.total, events: 1) }
}

/// The event ledger by key hash: a ledger file's bytes (`LedgerCodec`), plus the changes made since.
/// It is the largest thing the idle app keeps, so there the bytes are the file itself, mapped:
/// clean mapped pages don't count toward the process footprint. The record format has no code for
/// Gemini, which keeps no logs: its events are left out.
struct ContributionTable: Sendable {
    /// Records in key order.
    private var base = LedgerCodec.empty
    private(set) var isMapped = false
    /// What was put under a key since; nil when it was removed.
    private var changes: [UInt64: Contribution?] = [:]
    private(set) var count = 0

    init() {}

    /// Nil when `data` isn't a ledger in key order, which the encoder always writes.
    init?(encoded data: Data, isMapped: Bool = false) {
        let keys = LedgerCodec.count(in: data)
        guard data.prefix(4) == LedgerCodec.empty, data.withUnsafeBytes({ raw in
            (1..<max(keys, 1)).allSatisfy { LedgerCodec.key(raw, $0 - 1) < LedgerCodec.key(raw, $0) }
        }) else { return nil }
        (base, self.isMapped, count) = (data, isMapped, keys)
    }

    init?(mappedFile url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(encoded: data, isMapped: true)
    }

    /// Records in any order; the last of those with the same key wins.
    init(_ records: [Contribution]) {
        for record in records { self[record.keyHash] = record }
    }

    private func stored(_ h: UInt64) -> Contribution? {
        base.withUnsafeBytes { raw in
            let end = LedgerCodec.count(in: base)
            var lo = 0, hi = end
            while lo < hi {
                let mid = (lo + hi) / 2
                if LedgerCodec.key(raw, mid) < h { lo = mid + 1 } else { hi = mid }
            }
            return lo < end && LedgerCodec.key(raw, lo) == h ? LedgerCodec.record(raw, lo) : nil
        }
    }

    subscript(h: UInt64) -> Contribution? {
        get { changes[h] ?? stored(h) }
        set {
            if let newValue, LedgerCodec.providerByte(newValue.provider) == nil { return }
            count += (newValue == nil ? 0 : 1) - (self[h] == nil ? 0 : 1)
            changes[h] = .some(newValue)
            // In memory, changes are taken in once there are a good many of them.
            if !isMapped, changes.count >= max(2048, count / 4) { update { _ in } }
        }
    }

    /// Visits every record in key order.
    func forEach(_ body: (Contribution) -> Void) {
        var changed = changes.keys.sorted()[...]
        base.withUnsafeBytes { raw in
            for i in 0...LedgerCodec.count(in: base) {
                let h = i < LedgerCodec.count(in: base) ? LedgerCodec.key(raw, i) : nil
                while let next = changed.first, h.map({ next < $0 }) ?? true {
                    if let record = changes[next]! { body(record) }
                    changed.removeFirst()
                }
                if let h, changed.first != h { body(LedgerCodec.record(raw, i)) }
            }
        }
    }

    /// Removes every record matching `predicate` and returns them.
    mutating func removeAll(where predicate: (Contribution) -> Bool) -> [Contribution] {
        var gone: [Contribution] = []
        forEach { if predicate($0) { gone.append($0) } }
        for record in gone { self[record.keyHash] = nil }
        if !gone.isEmpty { update { _ in } }
        return gone
    }

    /// Rewrites every record, with no changes left pending.
    mutating func update(_ body: (inout Contribution) -> Void) {
        self = ContributionTable(encoded: LedgerCodec.encode(self, body)) ?? self
    }
}
