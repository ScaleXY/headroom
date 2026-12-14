import Foundation
import IOKit

/// A connection to the System Management Controller, which owns the fans and temperature sensors.
/// Anyone can read it; writing (fan speeds) needs root, which is why fan control runs in the helper.
/// Not thread-safe: use one per thread or queue.
public final class SMC {
    /// A four-character SMC key such as `F0Ac` (fan 0, actual speed) as the 32-bit code the SMC uses.
    public struct Key: Hashable, Sendable, CustomStringConvertible, ExpressibleByStringInterpolation {
        public let code: UInt32

        public init(_ name: String) {
            code = name.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
        }

        public init(stringLiteral name: String) { self.init(name) }
        public init(stringInterpolation: DefaultStringInterpolation) { self.init(String(stringInterpolation: stringInterpolation)) }
        public init(code: UInt32) { self.code = code }

        public var description: String {
            String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }, as: UTF8.self)
        }
    }

    /// A key's size and data type (`flt `, `ui8 `, ...).
    public struct KeyInfo: Sendable {
        public let size: Int
        public let type: Key
    }

    public enum Failure: Error, Equatable {
        case unavailable
        case call(kern_return_t)
        /// The SMC's own result code: 0x84 = key not found, 0x85/0x86 = not allowed.
        case result(UInt8)
        case badSize
    }

    private var connection: io_connect_t = 0
    private var infos: [Key: KeyInfo] = [:]

    public init() throws(Failure) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw .unavailable }
        defer { IOObjectRelease(service) }
        let r = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard r == kIOReturnSuccess else { throw .call(r) }
    }

    deinit { IOServiceClose(connection) }

    public func info(_ key: Key) throws(Failure) -> KeyInfo {
        if let known = infos[key] { return known }
        let out = try call(.info, key)
        let info = KeyInfo(size: Int(out.size), type: Key(code: out.type))
        infos[key] = info
        return info
    }

    public func read(_ key: Key) throws(Failure) -> [UInt8] {
        let info = try info(key)
        guard info.size <= 32 else { throw .badSize }
        let out = try call(.read, key, size: info.size)
        return withUnsafeBytes(of: out.bytes) { Array($0.prefix(info.size)) }
    }

    public func write(_ key: Key, _ bytes: [UInt8]) throws(Failure) {
        let info = try info(key)
        guard bytes.count == info.size, bytes.count <= 32 else { throw .badSize }
        _ = try call(.write, key, size: info.size, bytes: bytes)
    }

    public func has(_ key: Key) -> Bool { (try? info(key)) != nil }

    /// Every key the SMC knows, in its own order.
    public func allKeys() throws(Failure) -> [Key] {
        let count = try Self.uint(read("#KEY"))
        return (0..<count).compactMap { index in (try? call(.keyAtIndex, index: index)).map { Key(code: $0.key) } }
    }

    // MARK: Values

    /// Reads a number, whatever its type; nil for types this doesn't decode.
    public func number(_ key: Key) throws(Failure) -> Double? {
        Self.decode(try read(key), type: try info(key).type)
    }

    /// Writes a number in the key's own type.
    public func setNumber(_ key: Key, _ value: Double) throws(Failure) {
        let info = try info(key)
        guard let bytes = Self.encode(value, type: info.type, size: info.size) else { throw .badSize }
        try write(key, bytes)
    }

    static func decode(_ bytes: [UInt8], type: Key) -> Double? {
        switch type.description {
        case "flt " where bytes.count == 4:
            return Double(Float(bitPattern: UInt32(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })))
        case "ui8 ", "ui16", "ui32":
            return Double(uint(bytes))
        case "fpe2" where bytes.count == 2:
            return Double(uint(bytes)) / 4
        case "sp78" where bytes.count == 2:
            return Double(Int16(bitPattern: UInt16(uint(bytes)))) / 256
        default:
            return nil
        }
    }

    static func encode(_ value: Double, type: Key, size: Int) -> [UInt8]? {
        switch type.description {
        case "flt " where size == 4:
            return withUnsafeBytes(of: Float(value).bitPattern.littleEndian, Array.init)
        case "ui8 ", "ui16", "ui32":
            let v = UInt64(max(0, value.rounded()))
            return (0..<size).reversed().map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }
        case "fpe2" where size == 2:
            let v = UInt16(clamping: Int(max(0, value * 4).rounded()))
            return [UInt8(v >> 8), UInt8(v & 0xff)]
        default:
            return nil
        }
    }

    /// Unsigned integers are big-endian.
    static func uint(_ bytes: [UInt8]) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    // MARK: Kernel interface

    private enum Command: UInt8 {
        case read = 5, write = 6, keyAtIndex = 8, info = 9
    }

    /// `SMCKeyData_t` from AppleSMC, in its C layout (80 bytes).
    private struct Param {
        var key: UInt32 = 0
        /// The SMC's version and power limits, which nothing here uses.
        var unused: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0)
        /// The key's info.
        var size: UInt32 = 0, type: UInt32 = 0, attributes: UInt32 = 0
        var result: UInt8 = 0, status: UInt8 = 0, command: UInt8 = 0
        var index: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private func call(_ command: Command, _ key: Key = Key(code: 0), size: Int = 0, index: Int = 0, bytes: [UInt8] = []) throws(Failure) -> Param {
        var input = Param(key: key.code, size: UInt32(size), command: command.rawValue, index: UInt32(index)), output = Param()
        withUnsafeMutableBytes(of: &input.bytes) { $0.copyBytes(from: bytes) }
        var outputSize = MemoryLayout<Param>.stride
        let r = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &output, &outputSize)
        guard r == kIOReturnSuccess else { throw .call(r) }
        guard output.result == 0 else { throw .result(output.result) }
        return output
    }
}
