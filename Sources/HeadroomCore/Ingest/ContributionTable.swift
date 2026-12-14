import Foundation
import HeadroomKit

/// Compact storage for the event ledger: packed 72-byte records sorted by key hash, plus a small
/// overflow map for recent inserts. Replaces `[UInt64: Contribution]` (~4× smaller), which matters
/// because the ledger is the largest thing the idle app keeps in memory.
struct ContributionTable: Sendable {
    struct Packed: Sendable {
        var keyHash: UInt64
        var timestamp: Double
        var slot: Int32
        var file: UInt32
        var model: UInt16
        var project: UInt16
        /// bit 0: provider (1 = codex), bit 1: priced, bits 2–3: speed
        var flags: UInt8
        var newInput: UInt32, cacheWrite5m: UInt32, cacheWrite1h: UInt32, cacheRead: UInt32, output: UInt32
        var costInput: Int32, costCacheWrite: Int32, costCacheRead: Int32, costOutput: Int32

        init?(_ c: Contribution) {
            guard let providerBit = LedgerCodec.providerByte(c.provider) else { return nil }
            self.init(c, providerBit: providerBit)
        }

        init(_ c: Contribution, providerBit: UInt8) {
            keyHash = c.keyHash
            timestamp = c.timestamp
            slot = c.slot
            file = c.file
            model = c.model
            project = c.project
            let speedBits: UInt8 = switch c.speed { case .standard: 0; case .fast: 1; case .ultrafast: 2 }
            flags = providerBit | (c.priced ? 2 : 0) | (speedBits << 2)
            newInput = UInt32(clamping: c.tokens.newInput)
            cacheWrite5m = UInt32(clamping: c.tokens.cacheWrite5m)
            cacheWrite1h = UInt32(clamping: c.tokens.cacheWrite1h)
            cacheRead = UInt32(clamping: c.tokens.cacheRead)
            output = UInt32(clamping: c.tokens.output)
            costInput = Int32(clamping: c.cost.input)
            costCacheWrite = Int32(clamping: c.cost.cacheWrite)
            costCacheRead = Int32(clamping: c.cost.cacheRead)
            costOutput = Int32(clamping: c.cost.output)
        }

        var contribution: Contribution {
            let speed: Speed = switch (flags >> 2) & 3 { case 1: .fast; case 2: .ultrafast; default: .standard }
            return Contribution(
                keyHash: keyHash, provider: flags & 1 == 1 ? .codex : .claude, slot: slot, model: model, project: project,
                file: file, timestamp: timestamp,
                tokens: TokenCounts(newInput: Int64(newInput), cacheWrite5m: Int64(cacheWrite5m), cacheWrite1h: Int64(cacheWrite1h),
                                    cacheRead: Int64(cacheRead), output: Int64(output)),
                speed: speed,
                cost: ClassCost(input: Int64(costInput), cacheWrite: Int64(costCacheWrite), cacheRead: Int64(costCacheRead), output: Int64(costOutput)),
                priced: flags & 2 == 2
            )
        }
    }

    private var sorted: [Packed] = []
    private var overflow: [UInt64: Packed] = [:]
    private static let mergeThreshold = 2048

    /// Read-only, file-backed base records (the parent app). Clean mapped pages don't count
    /// toward the process footprint; changes live in `overflow` and `removed` until the next save.
    private var mapped: MappedLedger?
    private var removed: Set<UInt64> = []
    /// Overflow keys that shadow a mapped record (so `count` stays exact).
    private var shadowing = 0

    init() {}

    /// Maps a ledger file written by `LedgerCodec.encode`. Nil when the file is unusable.
    init?(mappedFile url: URL) {
        guard let m = MappedLedger(url: url) else { return nil }
        mapped = m
    }

    /// Builds from packed records (decode path). Sorts and collapses duplicates (the last wins,
    /// matching dictionary insertion) when needed.
    init(packed: [Packed]) {
        sorted = packed
        guard !zip(sorted, sorted.dropFirst()).allSatisfy({ $0.keyHash < $1.keyHash }) else { return }
        sorted.sort { $0.keyHash < $1.keyHash }
        var deduped: [Packed] = []
        deduped.reserveCapacity(sorted.count)
        for p in sorted {
            if deduped.last?.keyHash == p.keyHash { deduped[deduped.count - 1] = p } else { deduped.append(p) }
        }
        sorted = deduped
    }

    /// Builds from records in bulk.
    init(_ contributions: [Contribution]) {
        self.init(packed: contributions.compactMap { Packed($0) })
    }

    var isMapped: Bool { mapped != nil }

    var count: Int {
        guard let mapped else { return sorted.count + overflow.count }
        return mapped.count - removed.count + overflow.count - shadowing
    }

    /// Converts a mapped table to plain in-memory storage with nothing pending (rare: prune, reprice).
    private mutating func materialize() {
        guard mapped != nil || !overflow.isEmpty else { return }
        var all: [Packed] = []
        all.reserveCapacity(count)
        forEachPackedSorted { all.append($0) }
        self = ContributionTable(packed: all)
    }

    /// Where `h` is among `count` keys in ascending order.
    fileprivate static func index(of h: UInt64, count: Int, key: (Int) -> UInt64) -> Int? {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if key(mid) < h { lo = mid + 1 } else { hi = mid }
        }
        return lo < count && key(lo) == h ? lo : nil
    }

    private func index(of h: UInt64) -> Int? { Self.index(of: h, count: sorted.count) { sorted[$0].keyHash } }

    /// Where the mapped file holds `h`, unless that record was removed.
    private func mappedIndex(of h: UInt64) -> Int? { removed.contains(h) ? nil : mapped?.index(of: h) }

    subscript(h: UInt64) -> Contribution? {
        get {
            if let o = overflow[h] { return o.contribution }
            if let mapped { return mappedIndex(of: h).map { mapped.packed(at: $0).contribution } }
            return index(of: h).map { sorted[$0].contribution }
        }
        set {
            guard let newValue else {
                removeValue(forKey: h)
                return
            }
            guard let p = Packed(newValue) else { return }
            if mapped != nil {
                if overflow[h] == nil, mappedIndex(of: h) != nil { shadowing += 1 }
                if removed.remove(h) != nil { shadowing += 1 }
                overflow[h] = p
            } else if let i = index(of: h) {
                sorted[i] = p
            } else {
                overflow[h] = p
                if overflow.count >= Self.mergeThreshold { materialize() }
            }
        }
    }

    @discardableResult
    mutating func removeValue(forKey h: UInt64) -> Contribution? {
        let pending = overflow.removeValue(forKey: h)
        if let mapped {
            guard let i = mappedIndex(of: h) else { return pending?.contribution }
            if pending != nil { shadowing -= 1 }
            removed.insert(h)
            return (pending ?? mapped.packed(at: i)).contribution
        }
        return (pending ?? index(of: h).map { sorted.remove(at: $0) })?.contribution
    }

    var values: [Contribution] {
        var out: [Contribution] = []
        out.reserveCapacity(count)
        forEachPacked { out.append($0.contribution) }
        return out
    }

    /// Removes every record matching `predicate` and returns them.
    mutating func removeAll(where predicate: (Contribution) -> Bool) -> [Contribution] {
        materialize()
        var gone: [Contribution] = []
        sorted.removeAll { p in
            let c = p.contribution
            guard predicate(c) else { return false }
            gone.append(c)
            return true
        }
        return gone
    }

    /// Rewrites every record in place.
    mutating func update(_ body: (inout Contribution) -> Void) {
        materialize()
        for i in sorted.indices {
            var c = sorted[i].contribution
            body(&c)
            if let p = Packed(c) { sorted[i] = p }
        }
    }

    /// Visits the base records still current, merging in the overflow records named by `extra`
    /// (keys in ascending order) so that the visit stays in key order.
    private func forEachBase(mergingOverflow extra: [UInt64] = [], _ body: (Packed) -> Void) {
        var j = 0
        func drainExtra(below h: UInt64?) {
            while j < extra.count, h.map({ extra[j] < $0 }) ?? true {
                body(overflow[extra[j]]!)
                j += 1
            }
        }
        for i in 0..<(mapped?.count ?? sorted.count) {
            let h = mapped?.keyHash(at: i) ?? sorted[i].keyHash
            drainExtra(below: h)
            // Only a mapped record can be removed or shadowed: an in-memory one is changed in place.
            if mapped != nil, removed.contains(h) || overflow[h] != nil { continue }
            body(mapped?.packed(at: i) ?? sorted[i])
        }
        drainExtra(below: nil)
    }

    /// Visits every record in key order (merging the sorted base with the sorted overflow keys).
    func forEachPackedSorted(_ body: (Packed) -> Void) { forEachBase(mergingOverflow: overflow.keys.sorted(), body) }

    /// Visits every record without materializing an array (sorted part, then recent inserts).
    func forEachPacked(_ body: (Packed) -> Void) {
        forEachBase(body)
        overflow.values.forEach(body)
    }
}

/// A ledger file (`LedgerCodec` record format) mapped read-only.
final class MappedLedger: @unchecked Sendable {
    private let base: UnsafeMutableRawPointer
    private let length: Int
    let count: Int

    init?(url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= 4 else { return nil }
        length = Int(st.st_size)
        guard let p = mmap(nil, length, PROT_READ, MAP_PRIVATE, fd, 0), p != MAP_FAILED else { return nil }
        base = p
        let raw = UnsafeRawBufferPointer(start: p, count: length)
        guard raw.loadUnaligned(as: UInt32.self).littleEndian == LedgerCodec.magic else {
            munmap(p, length)
            return nil
        }
        count = (length - 4) / LedgerCodec.recordSize
        // Records must be sorted by key for binary search; the encoder writes them that way.
        // Every property is set by now, so failing runs `deinit`, which unmaps: no munmap here.
        for i in 1..<max(count, 1) where keyHash(at: i - 1) >= keyHash(at: i) {
            return nil
        }
    }

    deinit { munmap(base, length) }

    private var raw: UnsafeRawBufferPointer { UnsafeRawBufferPointer(start: base, count: length) }

    func keyHash(at i: Int) -> UInt64 {
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 4 + i * LedgerCodec.recordSize, as: UInt64.self))
    }

    func packed(at i: Int) -> ContributionTable.Packed { LedgerCodec.packed(raw, at: 4 + i * LedgerCodec.recordSize) }

    func index(of h: UInt64) -> Int? { ContributionTable.index(of: h, count: count, key: keyHash(at:)) }
}
