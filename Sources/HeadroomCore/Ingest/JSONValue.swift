import Foundation
import HeadroomKit

extension UnsafePointer<UInt8> {
    /// Offset of the first `needle` within bytes `from..<to`.
    @inline(__always) func find(_ needle: StaticString, from: Int = 0, to: Int) -> Int? {
        guard to > from, let hit = memmem(self + from, to - from, needle.utf8Start, needle.utf8CodeUnitCount) else { return nil }
        return UnsafeRawPointer(hit) - UnsafeRawPointer(self)
    }

    /// Offset of the first `byte` within bytes `from..<to`.
    @inline(__always) func find(_ byte: UInt8, from: Int = 0, to: Int) -> Int? {
        guard to > from, let hit = memchr(self + from, Int32(byte), to - from) else { return nil }
        return UnsafeRawPointer(hit) - UnsafeRawPointer(self)
    }
}

/// A JSON value read where it lies: a log line, or a part of one. Nothing is decoded until asked
/// for, so multi-MB tool-output lines cost only a skip (PLAN §4.2). A value that isn't there is an
/// empty one, so a path of keys reads straight through. Malformed input never traps.
struct JSONValue {
    let p: UnsafePointer<UInt8>
    let count: Int

    init(_ p: UnsafePointer<UInt8>, _ count: Int) {
        self.p = p
        self.count = count
    }

    private func slice(_ from: Int, _ to: Int) -> JSONValue { JSONValue(p + from, to - from) }

    // MARK: Searching the bytes

    func prefix(_ n: Int) -> JSONValue { slice(0, min(n, count)) }

    @inline(__always) func contains(_ needle: StaticString) -> Bool { p.find(needle, to: count) != nil }

    /// The string values that follow `needle` (`"key":"`) at any depth, without those longer than `limit`.
    func strings(after needle: StaticString, limit: Int) -> some Sequence<JSONValue> {
        sequence(state: 0) { at in
            while let hit = p.find(needle, from: at, to: count) {
                at = hit + needle.utf8CodeUnitCount
                guard let end = p.find(0x22, from: at, to: at + min(count - at, limit)) else { continue }
                defer { at = end }
                return slice(at - 1, end + 1)
            }
            return nil
        }
    }

    /// The text between `open` and `close`, for the harness's own XML-ish notices.
    func between(_ open: StaticString, _ close: StaticString, limit: Int = 400) -> String? {
        guard let at = p.find(open, to: count) else { return nil }
        let start = at + open.utf8CodeUnitCount
        return p.find(close, from: start, to: min(count, start + limit)).map { slice(start, $0).text }
    }

    /// The first well-formed `[hr:RUN:PATH]`. Tags are plain ASCII, so the (possibly huge, escaped)
    /// prompt around them is never decoded.
    var firstTag: TaskRef? {
        var at = 0
        while let open = p.find("[hr:", from: at, to: count) {
            at = open + 4
            if let end = p.find(0x5D, from: at, to: min(count, at + TaskRunID.maxLength + TaskPath.maxLength + 2)),
               let ref = TaskRef(slice(at, end).text) { return ref }
        }
        return nil
    }

    // MARK: Objects and arrays

    @inline(__always) private func isSpace(_ i: Int) -> Bool { p[i] == 0x20 || p[i] == 0x0A || p[i] == 0x0D || p[i] == 0x09 }

    @inline(__always) private func skipSpace(_ i: Int) -> Int {
        var i = i
        while i < count, isSpace(i) { i += 1 }
        return i
    }

    /// Index just past the closing quote of the string starting at `i` (which must be `"`).
    private func skipString(_ i: Int) -> Int? {
        guard i < count, p[i] == 0x22 else { return nil }
        var j = i + 1
        while let at = p.find(0x22, from: j, to: count) {
            var k = at - 1
            while k > i && p[k] == 0x5C { k -= 1 }
            // An even run of backslashes before it: the quote is not escaped.
            if (at - 1 - k) % 2 == 0 { return at + 1 }
            j = at + 1
        }
        return nil
    }

    /// Index just past the value starting at `i`.
    private func skipValue(_ i: Int) -> Int? {
        var j = i, depth = 0
        while j < count {
            switch p[j] {
            case 0x22:
                guard let end = skipString(j) else { return nil }
                if depth == 0 { return end }
                j = end
                continue
            case 0x7B, 0x5B:
                depth += 1
            case 0x7D, 0x5D:
                depth -= 1
                if depth == 0 { return j + 1 }
                if depth < 0 { return nil }
            default:
                // A number or a word ends where the next thing starts.
                if depth == 0 {
                    while j < count, p[j] != 0x2C, p[j] != 0x7D, p[j] != 0x5D, !isSpace(j) { j += 1 }
                    return j > i ? j : nil
                }
            }
            j += 1
        }
        return nil
    }

    /// Walks an object (`open` is `{`) or array (`[`), calling `body` with each key (empty in an
    /// array) and value until it returns false. False on malformed input.
    @inline(__always) private func walk(_ open: UInt8, _ body: (JSONValue, JSONValue) -> Bool) -> Bool {
        let close = open + 2
        var i = skipSpace(0)
        guard i < count, p[i] == open else { return false }
        i = skipSpace(i + 1)
        if i < count, p[i] == close { return true }
        while i < count {
            var key = slice(i, i)
            if open == 0x7B {
                guard let end = skipString(i) else { return false }
                key = slice(i, end)
                i = skipSpace(end)
                guard i < count, p[i] == 0x3A else { return false }
                i = skipSpace(i + 1)
            }
            guard let end = skipValue(i) else { return false }
            if !body(key, slice(i, end)) { return true }
            i = skipSpace(end)
            guard i < count, p[i] == 0x2C else { return i < count && p[i] == close }
            i = skipSpace(i + 1)
        }
        return false
    }

    /// The members of the object, or the `first` few, with those after them left unread.
    func object(first limit: Int = .max) -> JSONObject {
        var object = JSONObject()
        object.members.reserveCapacity(min(limit, 16))
        object.isWhole = walk(0x7B) {
            object.members.append(($0, $1))
            return object.members.count < limit
        }
        return object
    }

    var object: JSONObject { object() }

    /// The elements of the array, up to any damage in it.
    var elements: [JSONValue] {
        var elements: [JSONValue] = []
        _ = walk(0x5B) { elements.append($1); return true }
        return elements
    }

    // MARK: Values

    var exists: Bool { count > 0 }
    var isNull: Bool { exists && p[0] == 0x6E }
    var isString: Bool { raw != nil }

    /// The bytes as text, whatever they are.
    private var text: String { String(decoding: UnsafeBufferPointer(start: p, count: count), as: UTF8.self) }

    /// The bytes between a string's quotes: the string itself when it has no escapes.
    private var raw: JSONValue? { count >= 2 && p[0] == 0x22 && p[count - 1] == 0x22 ? slice(1, count - 1) : nil }

    /// Decoded whole, for small values.
    var decoded: Any? { try? JSONSerialization.jsonObject(with: Data(bytes: p, count: count), options: [.fragmentsAllowed]) }

    /// A string's text. Escapes are rare in the ones read.
    var string: String? { raw.flatMap { p.find(0x5C, to: count) == nil ? $0.text : decoded as? String } }

    /// The text of a message's or a tool result's content: the string, or its first text block.
    var firstText: String? { isString ? string : elements.lazy.compactMap { $0.object["text"].string }.first }

    /// The start of a string as the line has it, escapes and all.
    func rawText(limit: Int) -> String { raw?.prefix(limit).text ?? "" }

    /// A short string's text as a label: cleaned, and cut to `limit`.
    func label(_ limit: Int) -> String? { count <= 8192 ? TaskText.clean(string, limit: limit) : nil }

    /// Whether a string starts with `prefix`, as the line has it.
    func startsWith(_ prefix: StaticString) -> Bool {
        raw.map { $0.count >= prefix.utf8CodeUnitCount && memcmp($0.p, prefix.utf8Start, prefix.utf8CodeUnitCount) == 0 } ?? false
    }

    /// Whether it is the string `name`: ASCII, no escapes.
    static func == (value: JSONValue, name: StaticString) -> Bool { value.count == name.utf8CodeUnitCount + 2 && value.startsWith(name) }
    static func ~= (name: StaticString, value: JSONValue) -> Bool { value == name }

    /// An ISO-8601 string as seconds since 1970.
    var time: Double? { raw.flatMap { FastTimestamp.parse(UnsafeBufferPointer(start: $0.p, count: $0.count)) } }

    /// An integer (`12`, `-3`, `12.0`). Null and non-numbers are nil.
    var int: Int64? {
        let negative = exists && p[0] == 0x2D
        var i = negative ? 1 : 0, value: Int64 = 0
        while i < count, 0x30...0x39 ~= p[i] {
            value = value &* 10 &+ Int64(p[i] - 0x30)
            i += 1
        }
        guard i > (negative ? 1 : 0) else { return nil }
        if i < count, p[i] == 0x2E || p[i] == 0x65 || p[i] == 0x45 {
            // `Int64(_:)` traps on a value out of range (`1e30`); such a number is not a count.
            return Double(text).flatMap { Int64(exactly: $0.rounded(.towardZero)) }
        }
        // Wrapping, like the digits above: `-value` traps when a 19-digit number wrapped to `Int64.min`.
        return negative ? 0 &- value : value
    }

    /// A token count within what the ledger stores (`Contribution` keeps UInt32), so
    /// the sums over a line's counts can't overflow on a damaged number.
    var tokens: Int64 { min(max(int ?? 0, 0), Int64(UInt32.max)) }

    var double: Double? { isNull ? nil : Double(text) }

    var bool: Bool? { count < 4 ? nil : p[0] == 0x74 ? true : p[0] == 0x66 ? false : nil }
}

/// What an object held when it was read: each lookup is one pass over its keys.
struct JSONObject {
    fileprivate(set) var members: [(key: JSONValue, value: JSONValue)] = []
    /// Whether it was well formed as far as it was read.
    fileprivate(set) var isWhole = false

    subscript(name: StaticString) -> JSONValue {
        members.last { $0.key == name }?.value ?? JSONValue(name.utf8Start, 0)
    }
}

/// Fast parser for the ISO-8601 timestamps in Claude and Codex logs
/// (`2026-10-17T10:00:00.000Z`, `2026-10-18T04:39:59.548985+00:00`). Returns seconds since 1970.
enum FastTimestamp {
    static func parse(_ b: UnsafeBufferPointer<UInt8>) -> Double? {
        guard b.count >= 19 else { return nil }
        /// The number in the `width` digits at `i`.
        @inline(__always) func number(_ i: Int, _ width: Int = 2) -> Int? {
            var v = 0
            for j in i..<i + width {
                guard b[j] >= 0x30, b[j] <= 0x39 else { return nil }
                v = v * 10 + Int(b[j] - 0x30)
            }
            return v
        }
        guard let year = number(0, 4), let month = number(5), let day = number(8), let hour = number(11), let minute = number(14),
              let second = number(17), month >= 1, month <= 12, day >= 1, day <= 31 else { return nil }
        var i = 19
        var fraction = 0.0
        if i < b.count, b[i] == 0x2E {
            i += 1
            var scale = 0.1
            while i < b.count, let v = number(i, 1) {
                fraction += Double(v) * scale
                scale *= 0.1
                i += 1
            }
        }
        var offset = 0
        if i + 2 < b.count, b[i] == 0x2B || b[i] == 0x2D, let hours = number(i + 1) {
            // `+05:30` or `+0530`.
            let colon = i + 5 < b.count && b[i + 3] == 0x3A
            let minutes = (colon ? number(i + 4) : i + 4 < b.count ? number(i + 3) : nil) ?? 0
            offset = (hours * 60 + minutes) * 60 * (b[i] == 0x2D ? -1 : 1)
        }
        let seconds = daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second - offset
        return Double(seconds) + fraction
    }

    /// Howard Hinnant's days-from-civil.
    static func daysFromCivil(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y - 1 : y
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * ((m + 9) % 12) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}
