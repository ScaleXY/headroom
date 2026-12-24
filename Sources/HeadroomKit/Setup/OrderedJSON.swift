import Foundation

/// A JSON value that keeps object keys in file order and numbers as written, so a settings file
/// Headroom edits changes only where Headroom edits it. Written the way Claude Code and Codex
/// write their own files: two-space indentation, `"key": value`.
enum OrderedJSON: Equatable, Sendable {
    case object([Member])
    case array([OrderedJSON])
    case string(String)
    /// The number's text as it appeared.
    case number(String)
    case bool(Bool)
    case null

    struct Member: Equatable, Sendable {
        var key: String
        var value: OrderedJSON
        init(_ key: String, _ value: OrderedJSON) { self.key = key; self.value = value }
    }

    struct ParseError: Error, Sendable {
        var message: String
        var offset: Int
    }

    var members: [Member]? { if case .object(let m) = self { m } else { nil } }
    var elements: [OrderedJSON]? { if case .array(let a) = self { a } else { nil } }
    var string: String? { if case .string(let s) = self { s } else { nil } }

    /// An object's value for `key` (the first, if repeated). Setting nil removes every `key`;
    /// setting a value replaces the first in place or appends at the end.
    subscript(key: String) -> OrderedJSON? {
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

    static func parse(_ data: Data) throws(ParseError) -> OrderedJSON {
        var p = Parser(bytes: [UInt8](data))
        p.skipSpace()
        let v = try p.value(depth: 0)
        p.skipSpace()
        guard p.peek == nil else { throw p.fail("unexpected text after the JSON value") }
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

        /// Steps over `text` when it is next.
        mutating func take(_ text: String) -> Bool {
            guard bytes[i...].starts(with: text.utf8) else { return false }
            i += text.utf8.count
            return true
        }

        mutating func value(depth: Int) throws(ParseError) -> OrderedJSON {
            guard depth < 512 else { throw fail("nested too deeply") }
            guard let c = peek else { throw fail("unexpected end") }
            if take("{") {
                return .object(try list(close: "}") { (p: inout Parser) throws(ParseError) -> Member in
                    guard p.peek == UInt8(ascii: "\"") else { throw p.fail("expected a key") }
                    let key = try p.string()
                    p.skipSpace()
                    guard p.take(":") else { throw p.fail("expected ':'") }
                    p.skipSpace()
                    return Member(key, try p.value(depth: depth + 1))
                })
            }
            if take("[") { return .array(try list(close: "]") { (p: inout Parser) throws(ParseError) -> OrderedJSON in try p.value(depth: depth + 1) }) }
            if take("true") { return .bool(true) }
            if take("false") { return .bool(false) }
            if take("null") { return .null }
            return c == UInt8(ascii: "\"") ? .string(try string()) : .number(try number())
        }

        /// After the opening bracket: the comma-separated items up to `close`.
        mutating func list<T>(close: String, _ item: (inout Parser) throws(ParseError) -> T) throws(ParseError) -> [T] {
            var items: [T] = []
            skipSpace()
            if take(close) { return items }
            while true {
                skipSpace()
                items.append(try item(&self))
                skipSpace()
                if take(close) { return items }
                guard take(",") else { throw fail(peek == nil ? "unexpected end" : "expected ',' or '\(close)'") }
            }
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

        mutating func hex4() throws(ParseError) -> UInt16 {
            guard let v = UInt16(String(decoding: bytes[i...].prefix(4), as: UTF8.self), radix: 16), i + 4 <= bytes.count else { throw fail("bad \\u escape") }
            i += 4
            return v
        }

        /// What follows a backslash, and the byte it stands for (`\u` apart).
        static let escapes = Dictionary(uniqueKeysWithValues: zip("\"\\/bfnrt".utf8, "\"\\/\u{08}\u{0C}\n\r\t".utf8))

        /// At the opening quote.
        mutating func string() throws(ParseError) -> String {
            i += 1
            var out: [UInt8] = []
            while !take("\"") {
                guard let c = peek else { throw fail("unterminated string") }
                if c < 0x20 { throw fail("control character in a string") }
                i += 1
                guard c == UInt8(ascii: "\\") else { out.append(c); continue }
                guard let e = peek else { throw fail("unterminated string") }
                i += 1
                if let plain = Self.escapes[e] { out.append(plain); continue }
                guard e == UInt8(ascii: "u") else { throw fail("bad escape") }
                var units = [try hex4()]
                // The first half of a pair takes the escape after it; a half on its own reads as U+FFFD.
                while UTF16.isLeadSurrogate(units[units.count - 1]), take("\\u") { units.append(try hex4()) }
                out += String(decoding: units, as: UTF16.self).utf8
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    // MARK: Writing

    /// Two-space indentation, as `JSON.stringify(value, null, 2)` writes it. `line` starts a line at this depth.
    func serialized(line: String = "\n") -> String {
        let inner = line + "  "
        func block(_ open: String, _ items: [String], _ close: String) -> String {
            items.isEmpty ? open + close : open + inner + items.joined(separator: "," + inner) + line + close
        }
        return switch self {
        case .object(let m): block("{", m.map { Self.quote($0.key) + ": " + $0.value.serialized(line: inner) }, "}")
        case .array(let a): block("[", a.map { $0.serialized(line: inner) }, "]")
        case .string(let s): Self.quote(s)
        case .number(let n): n
        case .bool(let b): "\(b)"
        case .null: "null"
        }
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.unicodeScalars.map { u in
            guard u.value < 0x20 || u == "\"" || u == "\\" else { return String(u) }
            let short = Parser.escapes.first { $0.value == u.value }
            return short.map { "\\" + String(Unicode.Scalar($0.key)) } ?? String(format: "\\u%04x", u.value)
        }.joined() + "\""
    }
}
