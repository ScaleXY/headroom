import Foundation

/// A byte span inside a buffer.
struct ByteSpan: Equatable {
    var start: Int
    var end: Int
    var count: Int { end - start }
}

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

    /// Bytes `from..<to` as text.
    func text(_ from: Int, _ to: Int) -> String {
        String(decoding: UnsafeBufferPointer(start: self + from, count: to - from), as: UTF8.self)
    }
}

/// Allocation-free JSON walker over one log line. It visits object keys and skips values it
/// doesn't need, so multi-MB tool-output lines are never decoded (PLAN §4.2). Malformed input
/// returns nil rather than trapping.
struct JSONScan {
    let p: UnsafePointer<UInt8>
    let count: Int

    init(_ p: UnsafePointer<UInt8>, _ count: Int) {
        self.p = p
        self.count = count
    }

    @inline(__always) static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 }

    @inline(__always) func skipSpace(_ i: Int) -> Int {
        var i = i
        while i < count, Self.isSpace(p[i]) { i += 1 }
        return i
    }

    /// Index just past the closing quote of the string starting at `i` (which must be `"`).
    func skipString(_ i: Int) -> Int? {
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

    /// Index just past the value starting at (or after whitespace from) `i`.
    func skipValue(_ i: Int) -> Int? {
        let i = skipSpace(i)
        guard i < count else { return nil }
        switch p[i] {
        case 0x22:
            return skipString(i)
        case 0x7B, 0x5B:
            var depth = 0
            var j = i
            while j < count {
                switch p[j] {
                case 0x22:
                    guard let e = skipString(j) else { return nil }
                    j = e
                    continue
                case 0x7B, 0x5B:
                    depth += 1
                case 0x7D, 0x5D:
                    depth -= 1
                    if depth == 0 { return j + 1 }
                default:
                    break
                }
                j += 1
            }
            return nil
        default:
            var j = i
            while j < count, p[j] != 0x2C, p[j] != 0x7D, p[j] != 0x5D, !Self.isSpace(p[j]) { j += 1 }
            return j > i ? j : nil
        }
    }

    /// Walks the object (`open` is `{`) or array (`[`) starting at `i`, calling `body` with each
    /// key (empty in an array) and value. False on malformed input.
    @inline(__always) private func walk(_ i: Int, open: UInt8, _ body: (ByteSpan, ByteSpan) -> Bool) -> Bool {
        let close = open + 2
        var i = skipSpace(i)
        guard i < count, p[i] == open else { return false }
        i = skipSpace(i + 1)
        if i < count, p[i] == close { return true }
        while i < count {
            var key = ByteSpan(start: i, end: i)
            if open == 0x7B {
                guard p[i] == 0x22, let keyEnd = skipString(i) else { return false }
                key = ByteSpan(start: i + 1, end: keyEnd - 1)
                i = skipSpace(keyEnd)
                guard i < count, p[i] == 0x3A else { return false }
                i = skipSpace(i + 1)
            }
            guard let end = skipValue(i) else { return false }
            if !body(key, ByteSpan(start: i, end: end)) { return true }
            let j = skipSpace(end)
            guard j < count else { return false }
            if p[j] == close { return true }
            guard p[j] == 0x2C else { return false }
            i = skipSpace(j + 1)
        }
        return false
    }

    /// Calls `body(keySpan, valueSpan)` for each member of the object starting at `i`.
    /// The key span excludes quotes. Returning false stops early. Returns false on malformed input.
    @discardableResult
    func forEachMember(_ i: Int, _ body: (ByteSpan, ByteSpan) -> Bool) -> Bool { walk(i, open: 0x7B, body) }

    /// Calls `body` with each element of the array starting at `i`. False on malformed input.
    @discardableResult
    func forEachElement(_ i: Int, _ body: (ByteSpan) -> Bool) -> Bool { walk(i, open: 0x5B) { body($1) } }

    /// A name in the line (an object key or a plain string value), matched against literals in
    /// a `switch`: ASCII, no escapes.
    struct Name {
        let start: UnsafePointer<UInt8>
        let count: Int

        init(start: UnsafePointer<UInt8>, count: Int) {
            self.start = start
            self.count = count
        }

        init(_ raw: UnsafeBufferPointer<UInt8>) { self.init(start: raw.baseAddress!, count: raw.count) }

        @inline(__always) static func ~= (name: StaticString, value: Name) -> Bool {
            value.count == name.utf8CodeUnitCount && memcmp(value.start, name.utf8Start, value.count) == 0
        }
    }

    /// Calls `body` with the key and value of every member of the object at `span`. False on
    /// malformed input.
    @discardableResult
    @inline(__always) func members(_ span: ByteSpan, _ body: (Name, ByteSpan) -> Void) -> Bool {
        walk(span.start, open: 0x7B) { k, v in
            body(Name(start: p + k.start, count: k.count), v)
            return true
        }
    }

    /// The members of the line itself.
    @discardableResult
    @inline(__always) func members(_ body: (Name, ByteSpan) -> Void) -> Bool { members(ByteSpan(start: 0, end: count), body) }

    /// True when the key span equals `name` (ASCII, no escapes).
    @inline(__always) func key(_ span: ByteSpan, is name: StaticString) -> Bool {
        name ~= Name(start: p + span.start, count: span.count)
    }

    /// Whether the value is a string, or an object.
    func isString(_ span: ByteSpan) -> Bool { p[skipSpace(span.start)] == 0x22 }
    func isObject(_ span: ByteSpan) -> Bool { p[skipSpace(span.start)] == 0x7B }

    /// Decodes a string value. Escaped strings fall back to JSONSerialization (rare for the fields we read).
    func string(_ span: ByteSpan) -> String? {
        guard let inner = rawString(span) else { return nil }
        if memchr(inner.baseAddress!, 0x5C, inner.count) == nil { return String(decoding: inner, as: UTF8.self) }
        let data = Data(UnsafeBufferPointer(start: p + span.start, count: span.count))
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) as? String
    }

    /// Raw bytes of a string value without quotes: the string itself when it has no escapes.
    /// Avoids a String allocation.
    func rawString(_ span: ByteSpan) -> UnsafeBufferPointer<UInt8>? {
        guard span.count >= 2, p[span.start] == 0x22, p[span.end - 1] == 0x22 else { return nil }
        return UnsafeBufferPointer(start: p + span.start + 1, count: span.count - 2)
    }

    /// Whether a string value is exactly `name` (no escapes).
    func string(_ span: ByteSpan, is name: StaticString) -> Bool {
        rawString(span).map { name ~= Name($0) } ?? false
    }

    /// An ISO-8601 string value as seconds since 1970.
    func time(_ span: ByteSpan) -> Double? { rawString(span).flatMap(FastTimestamp.parse) }

    /// The value's bytes as text, for `Double.init`.
    private func literal(_ span: ByteSpan) -> String { p.text(span.start, span.end) }

    /// Integer value (JSON numbers like `12`, `-3`, `12.0`). Null and non-numbers return nil.
    func int(_ span: ByteSpan) -> Int64? {
        var i = span.start
        guard i < span.end else { return nil }
        let negative = p[i] == 0x2D
        if negative { i += 1 }
        let digits = i
        var v: Int64 = 0
        while i < span.end, p[i] >= 0x30, p[i] <= 0x39 {
            v = v &* 10 &+ Int64(p[i] - 0x30)
            i += 1
        }
        guard i > digits else { return nil }
        if i < span.end, p[i] == 0x2E || p[i] == 0x65 || p[i] == 0x45 {
            // Fractional or exponent form: parse as Double.
            // `Int64(_:)` traps on a value out of range (`1e30`); such a number is not a count.
            return Double(literal(span)).flatMap { Int64(exactly: $0.rounded(.towardZero)) }
        }
        // Wrapping, like the digits above: `-v` traps when a 19-digit number wrapped to `Int64.min`.
        return negative ? 0 &- v : v
    }

    func double(_ span: ByteSpan) -> Double? {
        span.count > 0 && p[span.start] != 0x6E ? Double(literal(span)) : nil
    }

    func bool(_ span: ByteSpan) -> Bool? {
        guard span.count >= 4 else { return nil }
        return p[span.start] == 0x74 ? true : p[span.start] == 0x66 ? false : nil
    }

    func isNull(_ span: ByteSpan) -> Bool { span.count == 4 && p[span.start] == 0x6E }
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
