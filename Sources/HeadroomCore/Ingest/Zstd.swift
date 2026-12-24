import Foundation

/// Errors from the zstd decoder. Corrupt input always throws; it never traps.
public enum ZstdError: Error, Equatable, CustomStringConvertible, Sendable {
    case notZstd
    case unsupported(String)
    case corrupt(String)
    case truncated
    case checksumMismatch

    public var description: String {
        switch self {
        case .notZstd: "not a zstd stream"
        case .unsupported(let s): "unsupported zstd feature: \(s)"
        case .corrupt(let s): "corrupt zstd data: \(s)"
        case .truncated: "truncated zstd data"
        case .checksumMismatch: "zstd content checksum mismatch"
        }
    }
}

/// A pure-Swift Zstandard decoder (RFC 8878). Codex compresses rollouts older than about
/// ten days to `*.jsonl.zst`; Apple's Compression framework has no zstd (PLAN §14.3).
///
/// Supports every frame feature a standard encoder emits except dictionaries:
/// raw/RLE/compressed blocks, raw/RLE/Huffman (1 and 4 stream, treeless) literals,
/// predefined/RLE/FSE/repeat sequence tables, repeat offsets, content checksums,
/// skippable frames and concatenated frames.
public enum Zstd {
    /// The most a block may hold, compressed or not.
    static let maxBlock = 1 << 17

    /// Decodes every frame in `data`.
    public static func decompress(_ data: Data) throws -> Data {
        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress, raw.count > 0 else { throw ZstdError.notZstd }
            var src = ByteReader(p: base, count: raw.count)
            let out = ZstdOutput()
            while src.count > 0 {
                let isFirst = src.p == base, magic = try src.int(4)
                if magic == 0xFD2F_B528 {
                    try ZstdFrame(out).decode(&src)
                } else if magic & ~0xF == 0x184D_2A50 {
                    let skipped = try src.int(4)
                    _ = try src.bytes(skipped)
                } else {
                    throw isFirst ? ZstdError.notZstd : ZstdError.corrupt("bad frame magic")
                }
            }
            return out.takeData()
        }
    }
}

/// How many bits `value` takes: one more than the position of its highest set bit.
@inline(__always) private func bitLength(_ value: Int) -> Int { Int.bitWidth - value.leadingZeroBitCount }

// MARK: - Reading and writing

/// Bytes read front to back. Running out of them throws.
private struct ByteReader {
    var p: UnsafePointer<UInt8>
    var count: Int

    mutating func bytes(_ n: Int) throws -> UnsafePointer<UInt8> {
        guard count >= n else { throw ZstdError.truncated }
        defer { p += n; count -= n }
        return p
    }

    /// The next `n` (at most eight) bytes, little-endian.
    mutating func int(_ n: Int) throws -> Int {
        let p = try bytes(n)
        return (0..<n).reduce(0) { $0 | Int(p[$1]) << (8 * $1) }
    }

    mutating func slice(_ n: Int) throws -> ByteReader { ByteReader(p: try bytes(n), count: n) }
}

/// Backward bit reader: zstd's bitstreams are read from the last byte, below its highest set bit,
/// toward the first.
private struct BitReader {
    private let start: UnsafePointer<UInt8>
    /// Bits not read yet; negative once more were asked for than there were.
    private(set) var left: Int
    /// The next bits, from the top: at least 57 of them after a `reload`.
    private var window: UInt64 = 0

    init(_ src: ByteReader) throws {
        guard src.count > 0, src.p[src.count - 1] != 0 else { throw ZstdError.corrupt("missing bitstream end mark") }
        start = src.p
        left = 8 * (src.count - 1) + bitLength(Int(src.p[src.count - 1])) - 1
        reload()
    }

    /// Loads the eight bytes that end with the next bit. They may start before the stream: a frame's
    /// magic, its descriptor and a block header, eight bytes, come before any bitstream.
    @inline(__always) mutating func reload() {
        guard left >= 0 else { return }
        window = UnsafeRawPointer(start + ((left + 7) >> 3) - 8).loadUnaligned(as: UInt64.self) &<< UInt64(truncatingIfNeeded: -left & 7)
    }

    @inline(__always) func peek(_ n: Int) -> Int { Int(truncatingIfNeeded: (window &>> 1) &>> UInt64(truncatingIfNeeded: 63 - n)) }

    @inline(__always) mutating func read(_ n: Int) -> Int {
        defer { skip(n) }
        return peek(n)
    }

    @inline(__always) mutating func skip(_ n: Int) {
        window = window &<< UInt64(truncatingIfNeeded: n)
        left &-= n
    }
}

/// Growable malloc'd output that hands its bytes to `Data` without copying.
private final class ZstdOutput {
    private(set) var base: UnsafeMutablePointer<UInt8>?
    private var capacity = 0
    private(set) var count = 0
    /// Match copies may write this far past what they append.
    static let slack = 16

    deinit { free(base) }

    /// Makes room for `n` more bytes and returns where they go.
    @inline(__always) func room(for n: Int) -> UnsafeMutablePointer<UInt8> {
        if count + n + Self.slack > capacity {
            capacity = max(count + n + Self.slack, 2 * capacity)
            base = realloc(base, capacity)!.assumingMemoryBound(to: UInt8.self)
        }
        return base! + count
    }

    /// Counts in `n` bytes written where `room` said.
    @inline(__always) func advance(_ n: Int) { count += n }

    func append(_ bytes: UnsafePointer<UInt8>, _ n: Int) {
        room(for: n).update(from: bytes, count: n)
        count += n
    }

    func takeData() -> Data {
        defer { base = nil }
        return base.map { Data(bytesNoCopy: $0, count: count, deallocator: .free) } ?? Data()
    }
}

// MARK: - Tables

/// A decoding table, for FSE states or Huffman prefixes.
private final class ZstdTable {
    struct Entry {
        /// What the symbol stands for, and how many more bits of the stream add to it.
        var value: UInt32 = 0
        var extraBits: UInt8 = 0
        /// Where the next state starts and the bits that choose it; a Huffman code has only its length.
        var bits: UInt8 = 0
        var next: UInt16 = 0
    }

    /// The number of bits that index the table; nil until one has been read.
    private(set) var log: Int?
    let entries: UnsafeMutablePointer<Entry>
    private let maxLog: Int
    private let symbols: [Entry]
    private let predefined: [Int]

    /// A table whose symbols stand for consecutive ranges of values from `first` up, each as long
    /// as its `extraBits` can tell apart.
    init(maxLog: Int, first: Int = 0, extraBits: [Int], predefined: [Int] = []) {
        self.maxLog = maxLog
        self.predefined = predefined
        var value = first
        symbols = extraBits.map { bits in
            defer { value += 1 << bits }
            return Entry(value: UInt32(value), extraBits: UInt8(bits))
        }
        entries = .allocate(capacity: 1 << maxLog)
    }

    deinit { entries.deallocate() }

    /// Reads the table in the way a sequences section's header names.
    func read(mode: Int, _ src: inout ByteReader) throws {
        switch mode {
        case 0:
            buildFSE(predefined)
        case 1:
            let symbol = try src.int(1)
            guard symbol < symbols.count else { throw ZstdError.corrupt("RLE symbol") }
            entries[0] = symbols[symbol]
            log = 0
        case 2:
            try readFSE(&src)
        default:
            guard log != nil else { throw ZstdError.corrupt("repeat table without a previous table") }
        }
    }

    /// Reads an FSE table's header: how many of the states each symbol has (-1: one, at the end).
    func readFSE(_ src: inout ByteReader) throws {
        var at = 0
        /// The next `n` bits, from the lowest of the first byte up.
        func read(_ n: Int) throws -> Int {
            var bytes = src
            _ = try bytes.bytes(at >> 3)
            defer { at += n }
            return try bytes.int(((at & 7) + n + 7) >> 3) >> (at & 7) & (1 << n - 1)
        }
        let log = try read(4) + 5
        guard log <= maxLog else { throw ZstdError.corrupt("FSE accuracy log") }
        var states: [Int] = [], remaining = 1 << log
        while remaining > 0, states.count < symbols.count {
            // A value in 0...remaining + 1, the smallest ones in a bit less.
            let bits = bitLength(remaining + 1), low = 1 << (bits - 1) - 1, short = 1 << bits - 2 - remaining
            var value = try read(bits)
            if value & low < short {
                at -= 1
                value &= low
            } else if value > low {
                value -= short
            }
            states.append(value - 1)
            remaining -= abs(value - 1)
            if value == 1 {
                var zeros = 3
                while zeros == 3 {
                    zeros = try read(2)
                    states += repeatElement(0, count: zeros)
                }
            }
        }
        guard remaining == 0 else { throw ZstdError.corrupt("FSE distribution") }
        _ = try src.bytes((at + 7) >> 3)
        buildFSE(states)
    }

    /// `states` add up to a power of two.
    private func buildFSE(_ states: [Int]) {
        let size = states.reduce(0) { $0 + abs($1) }, log = bitLength(size) - 1
        var spread = [Int](repeating: 0, count: size), end = size, at = 0
        for (symbol, count) in states.enumerated() where count < 0 {
            end -= 1
            spread[end] = symbol
        }
        for (symbol, count) in states.enumerated() where count > 0 {
            for _ in 0..<count {
                spread[at] = symbol
                repeat { at = (at + size / 2 + size / 8 + 3) & (size - 1) } while at >= end
            }
        }
        var next = states.map(abs)
        for (i, symbol) in spread.enumerated() {
            let bits = log + 1 - bitLength(next[symbol])
            entries[i] = symbols[symbol]
            entries[i].bits = UInt8(bits)
            entries[i].next = UInt16(next[symbol] << bits - size)
            next[symbol] += 1
        }
        self.log = log
    }

    /// Builds a Huffman table from all but the last symbol's weight, which brings the total to a power of two.
    func buildHuffman(_ weights: [Int]) throws {
        guard weights.allSatisfy({ $0 <= maxLog }) else { throw ZstdError.corrupt("huffman weight") }
        let total = weights.reduce(0) { $0 + (1 << $1) >> 1 }, depth = bitLength(total), last = 1 << depth - total
        guard total > 0, depth <= maxLog, last.nonzeroBitCount == 1, weights.count < symbols.count else { throw ZstdError.corrupt("huffman weights") }
        // The longest codes, which have the lowest weight, come first.
        var at = entries
        for weight in 1...depth {
            for (symbol, w) in (weights + [bitLength(last)]).enumerated() where w == weight {
                var entry = symbols[symbol]
                entry.bits = UInt8(depth + 1 - weight)
                at.initialize(repeating: entry, count: 1 << (weight - 1))
                at += 1 << (weight - 1)
            }
        }
        log = depth
    }
}

/// `[(value, count)]` written out.
private func runs(_ runs: [(Int, Int)]) -> [Int] { runs.flatMap { repeatElement($0, count: $1) } }

// MARK: - Frames

/// One frame's decoder: its tables, the last literals and the repeat offsets carry over from block to block.
private final class ZstdFrame {
    private let out: ZstdOutput
    private let start: Int
    private let literals = UnsafeMutablePointer<UInt8>.allocate(capacity: Zstd.maxBlock)
    private var repeated = (1, 4, 8)

    private let huffman = ZstdTable(maxLog: 11, extraBits: runs([(0, 256)]))
    private let literalLengths = ZstdTable(
        maxLog: 9, extraBits: runs([(0, 16), (1, 4), (2, 2), (3, 2), (4, 1)]) + (6...16),
        predefined: runs([(4, 1), (3, 1), (2, 11), (1, 3), (2, 9), (3, 1), (2, 1), (1, 5), (-1, 4)]))
    private let offsets = ZstdTable(maxLog: 8, first: 1, extraBits: Array(0...31), predefined: runs([(1, 6), (2, 3), (1, 15), (-1, 5)]))
    private let matchLengths = ZstdTable(
        maxLog: 9, first: 3, extraBits: runs([(0, 32), (1, 4), (2, 2), (3, 2), (4, 2), (5, 1)]) + (7...16),
        predefined: runs([(1, 1), (4, 1), (3, 1), (2, 6), (1, 37), (-1, 7)]))

    init(_ out: ZstdOutput) {
        self.out = out
        start = out.count
    }

    deinit { literals.deallocate() }

    /// Decodes the frame after its magic.
    func decode(_ src: inout ByteReader) throws {
        let descriptor = try src.int(1), single = descriptor & 0x20 != 0
        guard descriptor & 8 == 0 else { throw ZstdError.corrupt("reserved frame header bit") }
        // The window's size: the whole output is kept, so it needs no tracking.
        if !single { _ = try src.int(1) }
        guard try src.int([0, 1, 2, 4][descriptor & 3]) == 0 else { throw ZstdError.unsupported("dictionary") }
        let sizeBytes = [single ? 1 : 0, 2, 4, 8][descriptor >> 6]
        let size = try src.int(sizeBytes) + (sizeBytes == 2 ? 256 : 0)
        guard 0..<(1 << 40) ~= size else { throw ZstdError.unsupported("frame larger than 1 TB") }
        // One allocation when the size is known, with what the last block asks for; a guess at it when not.
        _ = out.room(for: (sizeBytes == 0 ? 6 * src.count : size) + 2 * Zstd.maxBlock)

        var last = false
        while !last {
            let header = try src.int(3), count = header >> 3
            last = header & 1 == 1
            switch header >> 1 & 3 {
            case 0:
                out.append(try src.bytes(count), count)
            case 1:
                guard count <= Zstd.maxBlock else { throw ZstdError.corrupt("RLE block too large") }
                out.room(for: count).initialize(repeating: try src.bytes(1)[0], count: count)
                out.advance(count)
            case 2:
                guard count <= Zstd.maxBlock else { throw ZstdError.corrupt("block too large") }
                var block = try src.slice(count)
                let literals = try decodeLiterals(&block)
                try decodeSequences(&block, literals)
            default:
                throw ZstdError.corrupt("reserved block type")
            }
        }

        let count = out.count - start
        guard sizeBytes == 0 || count == size else { throw ZstdError.corrupt("frame content size mismatch") }
        if descriptor & 4 != 0 {
            let checksum = try src.int(4)
            guard checksum == Int(XXH64.hash(out.room(for: 0) - count, count) & 0xFFFF_FFFF) else { throw ZstdError.checksumMismatch }
        }
    }

    // MARK: Literals

    /// Reads a block's literals section: where its literals are (in the block itself when stored raw) and how many.
    private func decodeLiterals(_ src: inout ByteReader) throws -> ByteReader {
        guard src.count > 0 else { throw ZstdError.truncated }
        let type = Int(src.p[0] & 3), format = Int(src.p[0] >> 2 & 3)
        func checked(_ size: Int) throws -> Int {
            guard size <= Zstd.maxBlock else { throw ZstdError.corrupt("literals too large") }
            return size
        }
        if type < 2 {
            let size = try checked(try src.int([1, 2, 1, 3][format]) >> (format & 1 == 0 ? 3 : 4))
            if type == 0 { return try src.slice(size) }
            literals.initialize(repeating: try src.bytes(1)[0], count: size)
            return ByteReader(p: literals, count: size)
        }
        // Both sizes are `width` bits wide, packed after the four type and format bits.
        let header = try src.int([3, 3, 4, 5][format]), width = [10, 10, 14, 18][format]
        let size = try checked(header >> 4 & (1 << width - 1))
        var coded = try src.slice(header >> (4 + width))
        if type == 2 { try readHuffmanTable(&coded) }
        if format == 0 {
            try decodeHuffman(coded, to: literals, size)
        } else {
            // Four streams, with the sizes of the first three in front.
            let sizes = [try coded.int(2), try coded.int(2), try coded.int(2)], quarter = (size + 3) / 4
            guard size >= 3 * quarter else { throw ZstdError.corrupt("huffman segment size") }
            for (i, bytes) in sizes.enumerated() { try decodeHuffman(try coded.slice(bytes), to: literals + i * quarter, quarter) }
            try decodeHuffman(coded, to: literals + 3 * quarter, size - 3 * quarter)
        }
        return ByteReader(p: literals, count: size)
    }

    private func readHuffmanTable(_ src: inout ByteReader) throws {
        let header = try src.int(1)
        var weights: [Int] = []
        if header >= 128 {
            // Four bits each, the high ones first.
            let bytes = try src.bytes((header - 126) / 2)
            weights = (0..<header - 127).map { Int($0 % 2 == 0 ? bytes[$0 / 2] >> 4 : bytes[$0 / 2] & 15) }
        } else {
            var coded = try src.slice(header)
            let table = ZstdTable(maxLog: 6, extraBits: runs([(0, 256)]))
            try table.readFSE(&coded)
            var bits = try BitReader(coded)
            var states = (bits.read(table.log!), bits.read(table.log!))
            // Two states take turns; when the stream runs dry the other one still holds the last weight.
            repeat {
                guard weights.count < 255 else { throw ZstdError.corrupt("too many huffman weights") }
                let entry = table.entries[states.0]
                weights.append(Int(entry.value))
                bits.reload()
                states = (states.1, Int(entry.next) + bits.read(Int(entry.bits)))
            } while bits.left >= 0
            weights.append(Int(table.entries[states.0].value))
        }
        try huffman.buildHuffman(weights)
    }

    private func decodeHuffman(_ src: ByteReader, to out: UnsafeMutablePointer<UInt8>, _ count: Int) throws {
        guard let depth = huffman.log else { throw ZstdError.corrupt("treeless literals without a table") }
        var bits = try BitReader(src), i = 0
        let table = huffman.entries
        @inline(__always) func symbol() {
            let entry = table[bits.peek(depth)]
            out[i] = UInt8(truncatingIfNeeded: entry.value)
            bits.skip(Int(entry.bits))
            i += 1
        }
        // Five codes of up to 11 bits fit in what a reload gives.
        while i + 5 <= count {
            bits.reload()
            symbol(); symbol(); symbol(); symbol(); symbol()
        }
        bits.reload()
        while i < count { symbol() }
        guard bits.left == 0 else { throw ZstdError.corrupt("huffman stream length") }
    }

    // MARK: Sequences

    /// Reads a block's sequences and writes what they say: some of the literals, then a copy of earlier output.
    private func decodeSequences(_ src: inout ByteReader, _ source: ByteReader) throws {
        var source = source
        var count = try src.int(1)
        if count == 0 {
            guard src.count == 0 else { throw ZstdError.corrupt("data after empty sequences") }
            return out.append(source.p, source.count)
        }
        if count == 255 { count = try src.int(2) + 0x7F00 } else if count >= 128 { count = try (count - 128) << 8 + src.int(1) }
        let modes = try src.int(1)
        guard modes & 3 == 0 else { throw ZstdError.corrupt("reserved sequence mode bits") }
        try literalLengths.read(mode: modes >> 6, &src)
        try offsets.read(mode: modes >> 4 & 3, &src)
        try matchLengths.read(mode: modes >> 2 & 3, &src)

        guard src.count > 0 else { throw ZstdError.truncated }
        var bits = try BitReader(src)
        var literalState = bits.read(literalLengths.log!), offsetState = bits.read(offsets.log!), matchState = bits.read(matchLengths.log!)
        bits.reload()
        let literalTable = literalLengths.entries, offsetTable = offsets.entries, matchTable = matchLengths.entries
        var (r0, r1, r2) = repeated

        for left in stride(from: count - 1, through: 0, by: -1) {
            let l = literalTable[literalState], o = offsetTable[offsetState], m = matchTable[matchState]
            let code = Int(o.value) + bits.read(Int(o.extraBits))
            if o.extraBits > 25 { bits.reload() }
            let matched = Int(m.value) + bits.read(Int(m.extraBits))
            let copied = Int(l.value) + bits.read(Int(l.extraBits))
            bits.reload()

            let offset: Int
            if code > 3 {
                offset = code - 3
                (r0, r1, r2) = (offset, r0, r1)
            } else {
                // A repeat offset moves to the front of the history; with no literals the codes shift by one.
                let index = copied == 0 ? code + 1 : code
                offset = index == 1 ? r0 : index == 2 ? r1 : index == 3 ? r2 : max(r0 - 1, 1)
                (r0, r1, r2) = (offset, index == 1 ? r1 : r0, index > 2 ? r1 : r2)
            }

            if left > 0 {
                literalState = Int(l.next) + bits.read(Int(l.bits))
                matchState = Int(m.next) + bits.read(Int(m.bits))
                offsetState = Int(o.next) + bits.read(Int(o.bits))
                bits.reload()
            }

            guard copied <= source.count else { throw ZstdError.corrupt("literal length") }
            guard offset <= out.count + copied - start else { throw ZstdError.corrupt("match offset") }
            var to = out.room(for: copied + matched)
            to.update(from: source.p, count: copied)
            source.p += copied
            source.count -= copied
            to += copied
            if offset >= 16 {
                // Sixteen bytes at a time never overlap; the output has room for the excess.
                for i in stride(from: 0, to: matched, by: 16) {
                    let chunk = UnsafeRawPointer(to + i - offset).loadUnaligned(as: (UInt64, UInt64).self)
                    UnsafeMutableRawPointer(to + i).storeBytes(of: chunk, as: (UInt64, UInt64).self)
                }
            } else {
                for i in 0..<matched { to[i] = to[i - offset] }
            }
            out.advance(copied + matched)
        }
        guard bits.left == 0 else { throw ZstdError.corrupt("sequence bitstream length") }
        repeated = (r0, r1, r2)
        out.append(source.p, source.count)
    }
}

// MARK: - Checksum

enum XXH64 {
    private static let p1: UInt64 = 11_400_714_785_074_694_791
    private static let p2: UInt64 = 14_029_467_366_897_019_727
    private static let p3: UInt64 = 1_609_587_929_392_839_161
    private static let p4: UInt64 = 9_650_029_242_287_828_579
    private static let p5: UInt64 = 2_870_177_450_012_600_261

    @inline(__always) private static func rotl(_ x: UInt64, _ r: UInt64) -> UInt64 { (x &<< r) | (x &>> (64 - r)) }

    @inline(__always) private static func round(_ acc: UInt64, _ input: UInt64) -> UInt64 { rotl(acc &+ input &* p2, 31) &* p1 }

    static func hash(_ ptr: UnsafePointer<UInt8>, _ count: Int) -> UInt64 {
        let raw = UnsafeRawPointer(ptr)
        var i = 0, h = p5
        if count >= 32 {
            var lanes = SIMD4(p1 &+ p2, p2, 0, 0 &- p1)
            while i + 32 <= count {
                for j in 0..<4 { lanes[j] = round(lanes[j], raw.loadUnaligned(fromByteOffset: i + 8 * j, as: UInt64.self)) }
                i += 32
            }
            h = rotl(lanes[0], 1) &+ rotl(lanes[1], 7) &+ rotl(lanes[2], 12) &+ rotl(lanes[3], 18)
            for j in 0..<4 { h = (h ^ round(0, lanes[j])) &* p1 &+ p4 }
        }
        h = h &+ UInt64(count)
        while i + 8 <= count {
            h = rotl(h ^ round(0, raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)), 27) &* p1 &+ p4
            i += 8
        }
        if i + 4 <= count {
            h = rotl(h ^ UInt64(raw.loadUnaligned(fromByteOffset: i, as: UInt32.self)) &* p1, 23) &* p2 &+ p3
            i += 4
        }
        while i < count {
            h = rotl(h ^ UInt64(ptr[i]) &* p5, 11) &* p1
            i += 1
        }
        h = (h ^ h >> 33) &* p2
        h = (h ^ h >> 29) &* p3
        return h ^ h >> 32
    }
}
