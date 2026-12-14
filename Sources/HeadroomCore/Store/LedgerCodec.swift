import Foundation
import HeadroomKit

/// Fixed-size little-endian records for the event ledger, so `state.plist` stays one compact blob
/// instead of thousands of dictionaries.
enum LedgerCodec {
    /// keyHash 8 · timestamp 8 · slot 4 · file 4 · model 2 · project 2 · provider 1 · speed 1 · priced 1 · pad 1
    /// · tokens 5×8 · cost 4×8
    static let recordSize = 8 + 8 + 4 + 4 + 2 + 2 + 1 + 1 + 1 + 1 + 40 + 32
    static let magic: UInt32 = 0x4C47_5231 // "LGR1"

    static func providerByte(_ provider: Provider) -> UInt8? {
        switch provider {
        case .claude: 0
        case .codex: 1
        case .gemini: nil
        }
    }

    /// Encodes straight from the table (no intermediate arrays).
    static func encode(_ table: ContributionTable) -> Data {
        var data = Data(count: 4 + table.count * recordSize)
        data.withUnsafeMutableBytes { raw in
            var o = 0
            func put<T: FixedWidthInteger>(_ value: T) {
                raw.storeBytes(of: value.littleEndian, toByteOffset: o, as: T.self)
                o += MemoryLayout<T>.size
            }
            put(magic)
            table.forEach { c in
                let (tokens, cost) = (c.tokens, c.cost)
                put(c.keyHash); put(c.timestamp.bitPattern); put(c.slot); put(c.file); put(c.model); put(c.project)
                put(providerByte(c.provider) ?? 0); put(UInt8(c.speed == .fast ? 1 : c.speed == .ultrafast ? 2 : 0)); put(UInt8(cost.priced ? 1 : 0)); put(UInt8(0))
                put(tokens.newInput); put(tokens.cacheWrite5m); put(tokens.cacheWrite1h); put(tokens.cacheRead); put(tokens.output)
                put(cost.input); put(cost.cacheWrite); put(cost.cacheRead); put(cost.output)
            }
        }
        return data
    }

    /// Decodes one record at `offset` (the record format above).
    static func record(_ raw: UnsafeRawBufferPointer, at offset: Int) -> Contribution {
        var o = offset
        func get<T: FixedWidthInteger>() -> T {
            defer { o += MemoryLayout<T>.size }
            return T(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: T.self))
        }
        let keyHash: UInt64 = get(), timestamp: UInt64 = get(), slot: Int32 = get(), file: UInt32 = get()
        let model: UInt16 = get(), project: UInt16 = get()
        let provider: UInt8 = get(), speed: UInt8 = get(), priced: UInt8 = get(), _: UInt8 = get()
        return Contribution(
            keyHash: keyHash, provider: provider == 0 ? .claude : .codex, slot: slot, model: model, project: project,
            file: file, timestamp: Double(bitPattern: timestamp),
            tokens: TokenCounts(newInput: get(), cacheWrite5m: get(), cacheWrite1h: get(), cacheRead: get(), output: get()),
            speed: speed == 1 ? .fast : speed == 2 ? .ultrafast : .standard,
            cost: Cost(input: get(), cacheWrite: get(), cacheRead: get(), output: get(), priced: priced == 1))
    }

    /// Decodes straight into the table.
    static func decodeTable(_ data: Data) -> ContributionTable {
        data.withUnsafeBytes { raw in
            guard raw.count >= 4, raw.loadUnaligned(as: UInt32.self).littleEndian == magic else { return ContributionTable() }
            return ContributionTable((0..<(raw.count - 4) / recordSize).map { record(raw, at: 4 + $0 * recordSize) })
        }
    }
}
