import Foundation
import HeadroomKit

/// Prices one event, in the pricing engine's way. `priced` is false for models missing from the price table.
public typealias EventPricer = @Sendable (UsageEvent) -> Cost

/// Aggregated usage for one provider, quarter-hour slot, model and project.
public struct SlotKey: Hashable, Sendable {
    public var provider: Provider
    /// `floor(epochSeconds / 900)`. Quarter-hour slots align with local hours and days in every time zone.
    public var slot: Int32
    public var model: UInt16
    public var project: UInt16
}

public struct UsageTotals: Sendable, Hashable {
    public var tokens = TokenCounts.zero
    public var cost = Cost.zero
    /// Tokens on models with no price, included in `tokens` but not in `cost`.
    public var unpricedTokens: Int64 = 0
    public var events: Int = 0

    public var micros: Int64 { cost.micros }
    public var dollars: Double { cost.dollars }

    public static func + (a: UsageTotals, b: UsageTotals) -> UsageTotals {
        UsageTotals(tokens: a.tokens + b.tokens, cost: a.cost + b.cost, unpricedTokens: a.unpricedTokens + b.unpricedTokens, events: a.events + b.events)
    }

    /// The totals that cancel these out when added.
    static prefix func - (t: UsageTotals) -> UsageTotals {
        UsageTotals(tokens: .zero - t.tokens, cost: Cost(input: -t.cost.input, cacheWrite: -t.cost.cacheWrite, cacheRead: -t.cost.cacheRead,
                                                         output: -t.cost.output), unpricedTokens: -t.unpricedTokens, events: -t.events)
    }
}

/// Read-only, copy-on-write view of local usage, safe to query from the main thread.
public struct UsageBuckets: Sendable {
    public static let slotSeconds: Int = 900

    var slots: [SlotKey: UsageTotals] = [:]
    var models = Names()
    var projects = Names()

    public init() {}

    public static func slot(for date: Date) -> Int32 {
        Int32(clamping: Int((date.timeIntervalSince1970 / Double(slotSeconds)).rounded(.down)))
    }

    /// Every non-empty slot with its model and project names (bench, export, tests).
    public var allSlots: [(key: SlotKey, model: String, project: String, totals: UsageTotals)] {
        slots.map { k, v in (k, models[k.model] ?? "unknown", projects[k.project] ?? "—", v) }
    }

    /// The slots of a provider (nil: every one) in [from, to), rounded to quarter-hour slots.
    private func slots(_ provider: Provider?, from: Int32, to: Int32) -> some Sequence<(key: SlotKey, value: UsageTotals)> {
        slots.lazy.filter { $0.key.slot >= from && $0.key.slot < to && (provider == nil || $0.key.provider == provider) }
    }

    private func slots(_ provider: Provider?, from: Date, to: Date) -> some Sequence<(key: SlotKey, value: UsageTotals)> {
        slots(provider, from: Self.slot(for: from), to: Self.slot(for: to))
    }

    /// Usage in [from, to), rounded to quarter-hour slots.
    public func totals(_ provider: Provider? = nil, from: Date, to: Date) -> UsageTotals {
        slots(provider, from: from, to: to).reduce(UsageTotals()) { $0 + $1.value }
    }

    /// Models with any usage in [from, to), on quarter-hour slots.
    public func models(_ provider: Provider, from: Date, to: Date) -> Set<String> {
        Set(slots(provider, from: from, to: to).filter { $0.value.tokens.total > 0 }.compactMap { models[$0.key.model] })
    }

    /// Usage per bin for consecutive `edges` (n edges → n−1 bins).
    public func series(_ provider: Provider? = nil, edges: [Date]) -> [UsageTotals] {
        guard edges.count >= 2 else { return [] }
        let bounds = edges.map(Self.slot(for:))
        var out = [UsageTotals](repeating: UsageTotals(), count: edges.count - 1)
        for (k, v) in slots(provider, from: bounds.first!, to: bounds.last!) {
            // Binary search the bin.
            var l = 0, r = bounds.count - 1
            while r - l > 1 {
                let m = (l + r) / 2
                if bounds[m] <= k.slot { l = m } else { r = m }
            }
            out[l] = out[l] + v
        }
        return out
    }
}

/// Names by number, in the order they first came.
struct Names: Sendable {
    private(set) var all: [String]
    private var ids: [String: Int]

    init(_ names: [String] = []) {
        all = names
        ids = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { $1 })
    }

    subscript(id: some FixedWidthInteger) -> String? { Int(id) < all.count ? all[Int(id)] : nil }

    /// The number of `name`, a new one on first use.
    mutating func id<ID: FixedWidthInteger>(of name: String) -> ID {
        if ids[name] == nil {
            ids[name] = all.count
            all.append(name)
        }
        return ID(clamping: ids[name]!)
    }
}

/// The event ledger plus the buckets derived from it.
struct UsageLedger: Sendable {
    private(set) var entries = ContributionTable()
    private(set) var buckets = UsageBuckets()
    private(set) var files = Names()

    init() {}

    init(table: ContributionTable, models: [String], projects: [String], files: [String]) {
        (buckets.models, buckets.projects, self.files) = (Names(models), Names(projects), Names(files))
        entries = table
        table.forEach { count($0.totals, of: $0) }
    }

    /// Takes the entries from the file they were just written to. False when it doesn't hold them.
    mutating func map(_ file: URL) -> Bool {
        guard let table = ContributionTable(mappedFile: file), table.count == entries.count else { return false }
        entries = table
        return true
    }

    private mutating func count(_ totals: UsageTotals, of c: Contribution) {
        let key = SlotKey(provider: c.provider, slot: c.slot, model: c.model, project: c.project)
        let sum = buckets.slots[key, default: UsageTotals()] + totals
        buckets.slots[key] = sum.events <= 0 ? nil : sum
    }

    /// Adds an event. A repeated key keeps the last line within a file; across files the later
    /// timestamp wins, with the file path breaking ties (deterministic under parallel scans).
    /// Returns true when the ledger changed.
    @discardableResult
    mutating func add(_ event: UsageEvent, file path: String, price: Cost) -> Bool {
        guard LedgerCodec.providerByte(event.provider) != nil else { return false }
        let fileID: UInt32 = files.id(of: path)
        let ts = event.timestamp.timeIntervalSince1970
        let h = Bytes.hash((event.dedupeKey ?? "@\(path):\(ts)").utf8)
        if let old = entries[h] {
            if old.file != fileID, ts < old.timestamp || ts == old.timestamp && path < files[old.file] ?? "" { return false }
            count(-old.totals, of: old)
        }
        let c = Contribution(
            keyHash: h, provider: event.provider, slot: UsageBuckets.slot(for: event.timestamp),
            model: buckets.models.id(of: event.model), project: buckets.projects.id(of: event.project ?? "—"), file: fileID,
            timestamp: ts, tokens: event.tokens, speed: event.speed, cost: LedgerCodec.held(price))
        entries[h] = c
        count(c.totals, of: c)
        return true
    }

    mutating func retract(keys: [String]) {
        for k in keys {
            guard let old = entries[Bytes.hash(k.utf8)] else { continue }
            entries[old.keyHash] = nil
            count(-old.totals, of: old)
        }
    }

    /// Drops events older than `cutoff` (retention).
    mutating func prune(before cutoff: Date) {
        let t = cutoff.timeIntervalSince1970
        for c in entries.removeAll(where: { $0.timestamp < t }) { count(-c.totals, of: c) }
    }

    /// Recomputes every event's cost, e.g. after `pricing.override.json` changes.
    mutating func reprice(_ pricer: EventPricer) {
        let models = buckets.models
        entries.update { c in
            c.cost = LedgerCodec.held(pricer(UsageEvent(
                provider: c.provider, timestamp: Date(timeIntervalSince1970: c.timestamp),
                model: models[c.model] ?? "unknown", tokens: c.tokens, speed: c.speed)))
        }
        buckets.slots = [:]
        let repriced = entries
        repriced.forEach { count($0.totals, of: $0) }
    }
}
