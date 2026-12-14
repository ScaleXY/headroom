import Foundation
import HeadroomKit

/// Fixed-size little-endian records for the event ledger, so `state.plist` stays one compact blob
/// instead of thousands of dictionaries.
enum LedgerCodec {
    /// keyHash 8 · timestamp 8 · slot 4 · file 4 · model 2 · project 2 · provider 1 · speed 1 · priced 1 · pad 1
    /// · tokens 5×8 · cost 4×8
    static let recordSize = 8 + 8 + 4 + 4 + 2 + 2 + 1 + 1 + 1 + 1 + 40 + 32
    /// "LGR1", which a ledger's records follow.
    static let empty = Data([0x31, 0x52, 0x47, 0x4C])

    static func count(in data: Data) -> Int { max(data.count - 4, 0) / recordSize }

    static func providerByte(_ provider: Provider) -> UInt8? {
        switch provider {
        case .claude: 0
        case .codex: 1
        case .gemini: nil
        }
    }

    /// Encodes straight from the table (no intermediate arrays), each record as `change` leaves it.
    static func encode(_ table: ContributionTable, _ change: (inout Contribution) -> Void = { _ in }) -> Data {
        var data = empty + Data(count: table.count * recordSize)
        data.withUnsafeMutableBytes { raw in
            var o = 4
            func put<T: FixedWidthInteger>(_ value: T) {
                raw.storeBytes(of: value.littleEndian, toByteOffset: o, as: T.self)
                o += MemoryLayout<T>.size
            }
            table.forEach { c in
                var c = c
                change(&c)
                let (tokens, cost) = (c.tokens, c.cost)
                put(c.keyHash); put(c.timestamp.bitPattern); put(c.slot); put(c.file); put(c.model); put(c.project)
                put(providerByte(c.provider) ?? 0); put(UInt8(c.speed == .fast ? 1 : c.speed == .ultrafast ? 2 : 0)); put(UInt8(cost.priced ? 1 : 0)); put(UInt8(0))
                put(tokens.newInput); put(tokens.cacheWrite5m); put(tokens.cacheWrite1h); put(tokens.cacheRead); put(tokens.output)
                put(cost.input); put(cost.cacheWrite); put(cost.cacheRead); put(cost.output)
            }
        }
        return data
    }

    static func key(_ raw: UnsafeRawBufferPointer, _ i: Int) -> UInt64 {
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 4 + i * recordSize, as: UInt64.self))
    }

    /// Decodes record `i`. Its amounts are held to what a request can come to, so the sums over a
    /// damaged ledger can't overflow.
    static func record(_ raw: UnsafeRawBufferPointer, _ i: Int) -> Contribution {
        var o = 4 + i * recordSize
        func get<T: FixedWidthInteger>() -> T {
            defer { o += MemoryLayout<T>.size }
            return T(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: T.self))
        }
        func count() -> Int64 { Int64(UInt32(clamping: get() as Int64)) }
        let keyHash: UInt64 = get(), timestamp: UInt64 = get(), slot: Int32 = get(), file: UInt32 = get()
        let model: UInt16 = get(), project: UInt16 = get()
        let provider: UInt8 = get(), speed: UInt8 = get(), priced: UInt8 = get(), _: UInt8 = get()
        return Contribution(
            keyHash: keyHash, provider: provider == 0 ? .claude : .codex, slot: slot, model: model, project: project,
            file: file, timestamp: Double(bitPattern: timestamp),
            tokens: TokenCounts(newInput: count(), cacheWrite5m: count(), cacheWrite1h: count(), cacheRead: count(), output: count()),
            speed: speed == 1 ? .fast : speed == 2 ? .ultrafast : .standard,
            cost: held(Cost(input: get(), cacheWrite: get(), cacheRead: get(), output: get(), priced: priced == 1)))
    }

    /// A request's cost, no class of it over the $2,147 that 32 bits can say.
    static func held(_ cost: Cost) -> Cost {
        func held(_ micros: Int64) -> Int64 { Int64(Int32(clamping: micros)) }
        return Cost(input: held(cost.input), cacheWrite: held(cost.cacheWrite), cacheRead: held(cost.cacheRead), output: held(cost.output), priced: cost.priced)
    }

    static func decodeTable(_ data: Data) -> ContributionTable {
        if let table = ContributionTable(encoded: data) { return table }
        guard data.prefix(4) == empty else { return ContributionTable() }
        return ContributionTable(data.withUnsafeBytes { raw in (0..<count(in: data)).map { record(raw, $0) } })
    }
}
