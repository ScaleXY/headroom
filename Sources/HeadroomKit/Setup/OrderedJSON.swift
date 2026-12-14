import Foundation

/// A JSON value that keeps object keys in file order and numbers as written, so a settings file
/// Headroom edits changes only where Headroom edits it. Written the way Claude Code and Codex
/// write their own files: two-space indentation, `"key": value`.
public enum OrderedJSON: Equatable, Sendable {
    case object([Member])
    case array([OrderedJSON])
    case string(String)
    /// The number's text as it appeared.
    case number(String)
    case bool(Bool)
    case null

    public struct Member: Equatable, Sendable {
        public var key: String
        public var value: OrderedJSON
        public init(_ key: String, _ value: OrderedJSON) { self.key = key; self.value = value }
    }

    public struct ParseError: Error, Sendable {
        public var message: String
        public var offset: Int
    }

    public var members: [Member]? { if case .object(let m) = self { m } else { nil } }
    public var elements: [OrderedJSON]? { if case .array(let a) = self { a } else { nil } }
    public var string: String? { if case .string(let s) = self { s } else { nil } }

    /// An object's value for `key` (the first, if repeated). Setting nil removes every `key`;
    /// setting a value replaces the first in place or appends at the end.
    public subscript(key: String) -> OrderedJSON? {
        get { members?.first { $0.key == key }?.value }
        set {
            guard var m = members else { return }
            if let newValue {
                if let i = m.firstIndex(where: { $0.key == key }) { m[i].value = newValue } else { m.append(Member(key, newValue)) }
            } else {
                m.removeAll { $0.key == key }
            }
            self = .object(m)
        }
    }

    // MARK: Parsing

    public static func parse(_ data: Data) throws(ParseError) -> OrderedJSON {
        var p = Parser(bytes: [UInt8](data))
        p.skipSpace()
        let v = try p.value(depth: 0)
        p.skipSpace()
        guard p.i == p.bytes.count else { throw ParseError(message: "unexpected text after the JSON value", offset: p.i) }
        return v
    }

    struct Parser {
        let bytes: [UInt8]
        var i = 0

        var peek: UInt8? { i < bytes.count ? bytes[i] : nil }

        func fail(_ message: String) -> ParseError { ParseError(message: message, offset: i) }

        mutating func skipSpace() {
            while let c = peek, [0x20, 0x0A, 0x0D, 0x09].contains(c) { i += 1 }
        }

        /// Steps over `c` when it is next.
        mutating func take(_ c: Unicode.Scalar) -> Bool {
            guard peek == UInt8(ascii: c) else { return false }
            i += 1
            return true
        }

        mutating func value(depth: Int) throws(ParseError) -> OrderedJSON {
            guard depth < 512 else { throw fail("nested too deeply") }
            guard let c = peek else { throw fail("unexpected end") }
            switch c {
            case UInt8(ascii: "{"):
                return .object(try list(close: "}") { (p: inout Parser) throws(ParseError) -> Member in
                    guard p.peek == UInt8(ascii: "\"") else { throw p.fail("expected a key") }
                    let key = try p.string()
                    p.skipSpace()
                    guard p.take(":") else { throw p.fail("expected ':'") }
                    p.skipSpace()
                    return Member(key, try p.value(depth: depth + 1))
                })
            case UInt8(ascii: "["):
                return .array(try list(close: "]") { (p: inout Parser) throws(ParseError) -> OrderedJSON in try p.value(depth: depth + 1) })
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default: return .number(try number())
            }
        }

        /// At the opening bracket: the comma-separated items up to `close`.
        mutating func list<T>(close: Unicode.Scalar, _ item: (inout Parser) throws(ParseError) -> T) throws(ParseError) -> [T] {
            i += 1
            var items: [T] = []
            skipSpace()
            if take(close) { return items }
            while true {
                skipSpace()
                items.append(try item(&self))
                skipSpace()
                guard peek != nil else { throw fail("unexpected end") }
                if take(",") { continue }
                if take(close) { return items }
                throw fail("expected ',' or '\(close)'")
            }
        }

        mutating func literal(_ word: String) throws(ParseError) {
            guard bytes[i...].starts(with: word.utf8) else { throw fail("unexpected character") }
            i += word.utf8.count
        }

        mutating func number() throws(ParseError) -> String {
            let start = i
            func digits() -> Bool {
                let from = i
                while let c = peek, (0x30...0x39).contains(c) { i += 1 }
                return i > from
            }
            _ = take("-")
            guard digits() else { throw fail("unexpected character") }
            if take("."), !digits() { throw fail("bad number") }
            if take("e") || take("E") {
                _ = take("+") || take("-")
                guard digits() else { throw fail("bad number") }
            }
            return String(decoding: bytes[start..<i], as: UTF8.self)
        }

        mutating func hex4() throws(ParseError) -> UInt32 {
            guard i + 4 <= bytes.count, let v = UInt32(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16) else { throw fail("bad \\u escape") }
            i += 4
            return v
        }

        /// What follows a backslash, and the byte it stands for (`\u` apart).
        static let escapes = Dictionary(uniqueKeysWithValues: zip("\"\\/bfnrt".utf8, "\"\\/\u{08}\u{0C}\n\r\t".utf8))

        /// At the opening quote.
        mutating func string() throws(ParseError) -> String {
            i += 1
            var out: [UInt8] = []
            while true {
                guard let c = peek else { throw fail("unterminated string") }
                if c < 0x20 { throw fail("control character in a string") }
                i += 1
                if c == UInt8(ascii: "\"") { break }
                if c != UInt8(ascii: "\\") { out.append(c); continue }
                guard let e = peek else { throw fail("unterminated string") }
                i += 1
                if let plain = Self.escapes[e] {
                    out.append(plain)
                } else if e == UInt8(ascii: "u") {
                    var v = try hex4()
                    if (0xD800..<0xDC00).contains(v), i + 6 <= bytes.count, bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                        let save = i
                        i += 2
                        let low = try hex4()
                        if (0xDC00..<0xE000).contains(low) { v = 0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00) } else { i = save }
                    }
                    out.append(contentsOf: Array(String(Unicode.Scalar(v).map(Character.init) ?? "\u{FFFD}").utf8))
                } else {
                    throw fail("bad escape")
                }
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    // MARK: Writing

    /// Two-space indentation, as `JSON.stringify(value, null, 2)` writes it.
    public func serialized() -> String {
        var out = ""
        write(into: &out, indent: 0)
        return out
    }

    func write(into out: inout String, indent: Int) {
        /// An object or an array: one item a line, each after its `lead` (the key, for an object).
        func block(_ open: String, _ close: String, _ items: [(lead: String, value: OrderedJSON)]) {
            guard !items.isEmpty else { out += open + close; return }
            let pad = String(repeating: " ", count: indent)
            out += open + "\n"
            for (n, item) in items.enumerated() {
                out += pad + "  " + item.lead
                item.value.write(into: &out, indent: indent + 2)
                out += n == items.count - 1 ? "\n" : ",\n"
            }
            out += pad + close
        }
        switch self {
        case .object(let m): block("{", "}", m.map { (Self.quote($0.key) + ": ", $0.value) })
        case .array(let a): block("[", "]", a.map { ("", $0) })
        case .string(let s): out += Self.quote(s)
        case .number(let n): out += n
        case .bool(let b): out += b ? "true" : "false"
        case .null: out += "null"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where u.value < 0x20: out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }
}
