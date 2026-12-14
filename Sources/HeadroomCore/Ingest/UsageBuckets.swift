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
    var models: [String] = []
    var projects: [String] = []

    public init() {}

    public static func slot(for date: Date) -> Int32 {
        Int32(clamping: Int((date.timeIntervalSince1970 / Double(slotSeconds)).rounded(.down)))
    }

    private static func name(_ id: UInt16, in names: [String]) -> String? { Int(id) < names.count ? names[Int(id)] : nil }

    /// Every non-empty slot with its model and project names (bench, export, tests).
    public var allSlots: [(key: SlotKey, model: String, project: String, totals: UsageTotals)] {
        slots.map { k, v in (k, Self.name(k.model, in: models) ?? "unknown", Self.name(k.project, in: projects) ?? "—", v) }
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
        Set(slots(provider, from: from, to: to).filter { $0.value.tokens.total > 0 }.compactMap { Self.name($0.key.model, in: models) })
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

/// The event ledger plus the buckets derived from it.
struct UsageLedger: Sendable {
    var entries = ContributionTable()
    var buckets = UsageBuckets()
    var files: [String] = []
    private var modelIndex: [String: UInt16] = [:]
    private var projectIndex: [String: UInt16] = [:]
    private var fileIndex: [String: UInt32] = [:]

    init() {}

    init(table: ContributionTable, models: [String], projects: [String], files: [String]) {
        func index<ID: FixedWidthInteger>(_ names: [String]) -> [String: ID] {
            Dictionary(names.enumerated().map { ($1, ID($0)) }, uniquingKeysWith: { $1 })
        }
        buckets.models = models
        buckets.projects = projects
        self.files = files
        (modelIndex, projectIndex, fileIndex) = (index(models), index(projects), index(files))
        entries = table
        table.forEach { count($0.totals, of: $0) }
    }

    /// The index of `name` in `names`, appended on first use.
    private static func intern<ID: FixedWidthInteger>(_ name: String, _ names: inout [String], _ index: inout [String: ID]) -> ID {
        if let i = index[name] { return i }
        let i = ID(clamping: names.count)
        names.append(name)
        index[name] = i
        return i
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
        let fileID = Self.intern(path, &files, &fileIndex)
        let ts = event.timestamp.timeIntervalSince1970
        let h = Bytes.hash((event.dedupeKey ?? "@\(path):\(ts)").utf8)
        if let old = entries[h] {
            if old.file != fileID {
                let oldPath = Int(old.file) < files.count ? files[Int(old.file)] : ""
                if ts < old.timestamp || (ts == old.timestamp && path < oldPath) { return false }
            }
            count(-old.totals, of: old)
        }
        let c = Contribution(
            keyHash: h, provider: event.provider, slot: UsageBuckets.slot(for: event.timestamp),
            model: Self.intern(event.model, &buckets.models, &modelIndex),
            project: Self.intern(event.project ?? "—", &buckets.projects, &projectIndex), file: fileID,
            timestamp: ts, tokens: event.tokens, speed: event.speed, cost: price)
        entries[h] = c
        count(c.totals, of: c)
        return true
    }

    mutating func retract(keys: [String]) {
        for k in keys {
            if let old = entries.removeValue(forKey: Bytes.hash(k.utf8)) { count(-old.totals, of: old) }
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
            c.cost = pricer(UsageEvent(
                provider: c.provider, timestamp: Date(timeIntervalSince1970: c.timestamp),
                model: Int(c.model) < models.count ? models[Int(c.model)] : "unknown", tokens: c.tokens, speed: c.speed))
        }
        buckets.slots = [:]
        let repriced = entries
        repriced.forEach { count($0.totals, of: $0) }
    }
}
