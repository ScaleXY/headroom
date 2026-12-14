import Foundation
import libzstd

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

/// Zstandard decoding (RFC 8878) by the reference `libzstd`. Codex compresses rollouts older than
/// about ten days to `*.jsonl.zst`; Apple's Compression framework has no zstd (PLAN §14.3).
///
/// Every frame of the input is decoded: concatenated frames follow one another, skippable frames
/// are passed over, content checksums are verified. Frames that need a dictionary are refused.
public enum Zstd {
    public static let frameMagic: UInt32 = 0xFD2F_B528
    /// The most one input may decode to: a few bytes of zstd can claim any size.
    static let maxOutput = 1 << 32
    /// Room kept free for the next call: a block decodes to at most this much.
    static let maxBlock = 1 << 17

    /// True when the buffer starts with a zstd or skippable frame magic.
    public static func isZstd(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let m = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        return m == frameMagic || (m & 0xFFFF_FFF0) == 0x184D_2A50
    }

    /// Decodes every frame in `data`.
    public static func decompress(_ data: Data) throws -> Data {
        guard !data.isEmpty else { throw ZstdError.notZstd }
        guard let context = ZSTD_createDCtx() else { throw ZstdError.corrupt("no memory for a decoder") }
        defer { ZSTD_freeDCtx(context) }
        // Whatever window an encoder may ask for (`--long=31`): the output is held whole anyway.
        ZSTD_DCtx_setParameter(context, ZSTD_d_windowLogMax, 31)
        var capacity = 0
        var buffer: UnsafeMutableRawPointer?
        defer { free(buffer) }
        let count = try data.withUnsafeBytes { source in
            var input = ZSTD_inBuffer(src: source.baseAddress, size: source.count, pos: 0)
            var output = ZSTD_outBuffer(dst: nil, size: 0, pos: 0)
            var frameStart = 0
            var remaining = 0
            repeat {
                // A frame that says its size gets room for all of it, and libzstd then decodes it
                // in one pass straight into the output.
                var room = UInt64(maxBlock)
                if remaining == 0 {
                    frameStart = input.pos
                    let declared = ZSTD_getFrameContentSize(source.baseAddress! + input.pos, input.size - input.pos)
                    if declared < ZSTD_CONTENTSIZE_ERROR { room = max(room, declared) }
                }
                guard room <= UInt64(maxOutput - output.pos) else { throw ZstdError.unsupported("output larger than 4 GB") }
                if output.pos + Int(room) > capacity {
                    capacity = min(max(output.pos + Int(room), capacity * 2), maxOutput)
                    guard let grown = realloc(buffer, capacity) else { throw ZstdError.corrupt("no memory for the output") }
                    buffer = grown
                }
                (output.dst, output.size) = (buffer, capacity)
                let before = (input.pos, output.pos)
                remaining = ZSTD_decompressStream(context, &output, &input)
                if ZSTD_isError(remaining) != 0 {
                    switch ZSTD_getErrorCode(remaining) {
                    case ZSTD_error_checksum_wrong: throw ZstdError.checksumMismatch
                    case ZSTD_error_srcSize_wrong: throw ZstdError.truncated
                    case ZSTD_error_prefix_unknown where frameStart == 0: throw ZstdError.notZstd
                    case ZSTD_error_dictionary_wrong: throw ZstdError.unsupported("dictionary")
                    default: throw ZstdError.corrupt(String(cString: ZSTD_getErrorName(remaining)))
                    }
                }
                // The input ran out inside a frame.
                if before == (input.pos, output.pos) { throw ZstdError.truncated }
            } while remaining != 0 || input.pos < input.size
            return output.pos
        }
        guard count > 0, let bytes = buffer else { return Data() }
        buffer = nil
        return Data(bytesNoCopy: bytes, count: count, deallocator: .free)
    }
}
