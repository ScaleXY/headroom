import Foundation
import HeadroomKit

/// One deduplicated event's stored contribution, in 72 bytes: the ledger keeps every event in the
/// retention window, so dedupe is exact and a pricing change can reprice history, and it is the
/// largest thing the idle app keeps in memory.
struct Contribution: Sendable, Hashable {
    var keyHash: UInt64
    var timestamp: Double
    var slot: Int32
    var file: UInt32
    var model: UInt16
    var project: UInt16
    var provider: Provider
    var speed: Speed
    private var priced = true
    private var newInput: UInt32, cacheWrite5m: UInt32, cacheWrite1h: UInt32, cacheRead: UInt32, output: UInt32
    private var inputCost: Int32 = 0, cacheWriteCost: Int32 = 0, cacheReadCost: Int32 = 0, outputCost: Int32 = 0

    init(keyHash: UInt64, provider: Provider, slot: Int32, model: UInt16, project: UInt16, file: UInt32, timestamp: Double,
         tokens: TokenCounts, speed: Speed, cost: Cost) {
        (self.keyHash, self.timestamp, self.slot, self.file, self.model, self.project) = (keyHash, timestamp, slot, file, model, project)
        (self.provider, self.speed) = (provider, speed)
        newInput = UInt32(clamping: tokens.newInput)
        cacheWrite5m = UInt32(clamping: tokens.cacheWrite5m)
        cacheWrite1h = UInt32(clamping: tokens.cacheWrite1h)
        cacheRead = UInt32(clamping: tokens.cacheRead)
        output = UInt32(clamping: tokens.output)
        self.cost = cost
    }

    var tokens: TokenCounts {
        TokenCounts(newInput: Int64(newInput), cacheWrite5m: Int64(cacheWrite5m), cacheWrite1h: Int64(cacheWrite1h),
                    cacheRead: Int64(cacheRead), output: Int64(output))
    }

    var cost: Cost {
        get { Cost(input: Int64(inputCost), cacheWrite: Int64(cacheWriteCost), cacheRead: Int64(cacheReadCost), output: Int64(outputCost), priced: priced) }
        set {
            priced = newValue.priced
            inputCost = Int32(clamping: newValue.input)
            cacheWriteCost = Int32(clamping: newValue.cacheWrite)
            cacheReadCost = Int32(clamping: newValue.cacheRead)
            outputCost = Int32(clamping: newValue.output)
        }
    }

    var totals: UsageTotals { UsageTotals(tokens: tokens, cost: cost, unpricedTokens: priced ? 0 : tokens.total, events: 1) }
}

/// The event ledger by key hash: records in key order, in memory or in a mapped file, plus the
/// changes made to them since. The record format has no code for Gemini, which keeps no logs:
/// its events are left out.
struct ContributionTable: Sendable {
    private var sorted: [Contribution] = []
    /// Read-only, file-backed records in place of `sorted` (the parent app). Clean mapped pages
    /// don't count toward the process footprint.
    private var mapped: MappedLedger?
    /// What was put under a key since; nil when it was removed.
    private var changes: [UInt64: Contribution?] = [:]
    private(set) var count = 0
    /// In memory, changes are merged in once there are this many.
    private static let mergeThreshold = 2048

    init() {}

    /// Maps a ledger file written by `LedgerCodec.encode`. Nil when the file is unusable.
    init?(mappedFile url: URL) {
        guard let file = MappedLedger(url: url) else { return nil }
        mapped = file
        count = file.count
    }

    /// Records in any order; the last of those with the same key wins.
    init(_ records: [Contribution]) {
        sorted = records.filter { LedgerCodec.providerByte($0.provider) != nil }
        if !zip(sorted, sorted.dropFirst()).allSatisfy({ $0.keyHash < $1.keyHash }) {
            sorted = Dictionary(sorted.map { ($0.keyHash, $0) }, uniquingKeysWith: { $1 }).values.sorted { $0.keyHash < $1.keyHash }
        }
        count = sorted.count
    }

    var isMapped: Bool { mapped != nil }

    private func stored(_ h: UInt64) -> Contribution? {
        var lo = 0, hi = mapped?.count ?? sorted.count
        func key(_ i: Int) -> UInt64 { mapped?.keyHash(at: i) ?? sorted[i].keyHash }
        let end = hi
        while lo < hi {
            let mid = (lo + hi) / 2
            if key(mid) < h { lo = mid + 1 } else { hi = mid }
        }
        return lo < end && key(lo) == h ? mapped?.record(at: lo) ?? sorted[lo] : nil
    }

    subscript(h: UInt64) -> Contribution? {
        get { changes[h] ?? stored(h) }
        set {
            if let newValue, LedgerCodec.providerByte(newValue.provider) == nil { return }
            count += (newValue == nil ? 0 : 1) - (self[h] == nil ? 0 : 1)
            changes[h] = .some(newValue)
            if mapped == nil, changes.count >= Self.mergeThreshold { merge() }
        }
    }

    @discardableResult
    mutating func removeValue(forKey h: UInt64) -> Contribution? {
        defer { self[h] = nil }
        return self[h]
    }

    /// Visits every record in key order.
    func forEach(_ body: (Contribution) -> Void) {
        var changed = changes.keys.sorted()[...]
        func visitChanges(before h: UInt64?) {
            while let next = changed.first, h.map({ next < $0 }) ?? true {
                if let record = changes[next]! { body(record) }
                changed.removeFirst()
            }
        }
        for i in 0..<(mapped?.count ?? sorted.count) {
            let record = mapped?.record(at: i) ?? sorted[i]
            visitChanges(before: record.keyHash)
            if changed.first != record.keyHash { body(record) }
        }
        visitChanges(before: nil)
    }

    /// Holds everything in memory, with no changes pending.
    private mutating func merge() {
        guard mapped != nil || !changes.isEmpty else { return }
        var all: [Contribution] = []
        all.reserveCapacity(count)
        forEach { all.append($0) }
        self = ContributionTable(all)
    }

    /// Removes every record matching `predicate` and returns them.
    mutating func removeAll(where predicate: (Contribution) -> Bool) -> [Contribution] {
        merge()
        let gone = sorted.filter(predicate)
        sorted.removeAll(where: predicate)
        count = sorted.count
        return gone
    }

    /// Rewrites every record in place.
    mutating func update(_ body: (inout Contribution) -> Void) {
        merge()
        for i in sorted.indices { body(&sorted[i]) }
    }
}

/// A ledger file (`LedgerCodec` record format) mapped read-only.
final class MappedLedger: @unchecked Sendable {
    private let raw: UnsafeRawBufferPointer
    let count: Int

    init?(url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= 4, let base = mmap(nil, Int(st.st_size), PROT_READ, MAP_PRIVATE, fd, 0), base != MAP_FAILED else { return nil }
        raw = UnsafeRawBufferPointer(start: base, count: Int(st.st_size))
        count = (raw.count - 4) / LedgerCodec.recordSize
        // Records must be sorted by key for binary search; the encoder writes them that way.
        // Every property is set by now, so failing runs `deinit`, which unmaps.
        guard raw.loadUnaligned(as: UInt32.self).littleEndian == LedgerCodec.magic,
              (1..<max(count, 1)).allSatisfy({ keyHash(at: $0 - 1) < keyHash(at: $0) }) else { return nil }
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: raw.baseAddress!), raw.count) }

    func keyHash(at i: Int) -> UInt64 {
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 4 + i * LedgerCodec.recordSize, as: UInt64.self))
    }

    func record(at i: Int) -> Contribution { LedgerCodec.record(raw, at: 4 + i * LedgerCodec.recordSize) }
}
