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

    /// Encodes straight from the packed table (no intermediate arrays).
    static func encode(_ table: ContributionTable) -> Data {
        var data = Data(count: 4 + table.count * recordSize)
        data.withUnsafeMutableBytes { raw in
            var o = 0
            func put<each T: FixedWidthInteger>(_ values: repeat each T) {
                for value in repeat each values {
                    raw.storeBytes(of: value.littleEndian, toByteOffset: o, as: type(of: value))
                    o += MemoryLayout.size(ofValue: value)
                }
            }
            put(magic)
            table.forEachPackedSorted { p in
                put(p.keyHash, p.timestamp.bitPattern, p.slot, p.file, p.model, p.project)
                put(p.flags & 1, (p.flags >> 2) & 3, (p.flags >> 1) & 1, UInt8(0))
                put(Int64(p.newInput), Int64(p.cacheWrite5m), Int64(p.cacheWrite1h), Int64(p.cacheRead), Int64(p.output))
                put(Int64(p.costInput), Int64(p.costCacheWrite), Int64(p.costCacheRead), Int64(p.costOutput))
            }
        }
        return data
    }

    /// Decodes one record at `offset` (the record format above).
    static func packed(_ raw: UnsafeRawBufferPointer, at offset: Int) -> ContributionTable.Packed {
        var o = offset
        func get<T: FixedWidthInteger>() -> T {
            defer { o += MemoryLayout<T>.size }
            return T(littleEndian: raw.loadUnaligned(fromByteOffset: o, as: T.self))
        }
        let keyHash: UInt64 = get(), timestamp: UInt64 = get(), slot: Int32 = get(), file: UInt32 = get()
        let model: UInt16 = get(), project: UInt16 = get()
        let provider: UInt8 = get(), speed: UInt8 = get(), priced: UInt8 = get(), _: UInt8 = get()
        return ContributionTable.Packed(Contribution(
            keyHash: keyHash, provider: provider == 0 ? .claude : .codex, slot: slot, model: model, project: project,
            file: file, timestamp: Double(bitPattern: timestamp),
            tokens: TokenCounts(newInput: get(), cacheWrite5m: get(), cacheWrite1h: get(), cacheRead: get(), output: get()),
            speed: speed == 1 ? .fast : speed == 2 ? .ultrafast : .standard,
            cost: ClassCost(input: get(), cacheWrite: get(), cacheRead: get(), output: get()), priced: priced == 1),
            providerBit: provider == 0 ? 0 : 1)
    }

    /// Decodes straight into the packed table.
    static func decodeTable(_ data: Data) -> ContributionTable {
        data.withUnsafeBytes { raw in
            guard raw.count >= 4, raw.loadUnaligned(as: UInt32.self).littleEndian == magic else { return ContributionTable() }
            return ContributionTable(packed: (0..<(raw.count - 4) / recordSize).map { packed(raw, at: 4 + $0 * recordSize) })
        }
    }
}
