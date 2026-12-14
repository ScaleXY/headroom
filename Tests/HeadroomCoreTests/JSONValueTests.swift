import Foundation
import Testing
@testable import HeadroomCore

/// The text's bytes, for the parsers that read a mapped file in place.
func withBytes<T>(_ text: String, _ body: (UnsafePointer<UInt8>, Int) -> T) -> T {
    Array(text.utf8).withUnsafeBufferPointer { body($0.baseAddress!, $0.count) }
}

private func withValue<T>(_ text: String, _ body: (JSONValue) -> T) -> T {
    withBytes(text) { body(JSONValue($0, $1)) }
}

@Suite("JSONValue")
struct JSONValueTests {
    @Test func visitsTopLevelKeysAndSkipsValues() {
        let line = #"{"a":"x\"y","big":{"model":"inner","list":[1,{"usage":{}}]},"model":"outer","n":-42,"f":1.5e2,"t":true,"z":null}"#
        let seen = withValue(line) { $0.object.members.map(\.key.string) }
        #expect(seen == ["a", "big", "model", "n", "f", "t", "z"])
    }

    @Test func readsValues() {
        let line = #"{"s":"plain","e":"tab\tquote\"","n":-42,"f":12.0,"t":true,"z":null}"#
        withValue(line) { line in
            let values = line.object
            #expect(values["s"].string == "plain")
            #expect(values["e"].string == "tab\tquote\"")
            #expect(values["n"].int == -42)
            #expect(values["f"].int == 12)
            #expect(values["t"].bool == true)
            #expect(values["z"].isNull)
            #expect(values["z"].int == nil)
        }
    }

    @Test func escapedBackslashBeforeQuoteEndsString() {
        let line = #"{"a":"ends with backslash\\","b":1}"#
        let b = withValue(line) { $0.object["b"].int }
        #expect(b == 1)
    }

    @Test func malformedInputReturnsFalse() {
        for bad in [#"{"a":"unterminated"#, #"{"a" 1}"#, #"["not","object"]"#, #"{"a":{"b":1}"#, ""] {
            let ok = withValue(bad.isEmpty ? " " : bad) { $0.object.isWhole }
            #expect(!ok, "\(bad)")
        }
    }

    @Test func parsesTimestamps() throws {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let cases = [
            ("2026-10-17T10:00:00.000Z", "2026-10-17T10:00:00.000Z"),
            ("2026-10-18T04:39:59.548985+00:00", "2026-10-18T04:39:59.548Z"),
            ("2026-10-18T10:09:59.500+05:30", "2026-10-18T04:39:59.500Z"),
            ("2024-02-29T23:59:59Z", "2024-02-29T23:59:59.000Z"),
        ]
        for (input, expected) in cases {
            let parsed = Array(input.utf8).withUnsafeBufferPointer { FastTimestamp.parse($0) }
            let want = try #require(iso.date(from: expected)).timeIntervalSince1970
            #expect(abs(try #require(parsed) - want) < 0.001, "\(input)")
        }
        #expect(Array("not a time at all!!".utf8).withUnsafeBufferPointer { FastTimestamp.parse($0) } == nil)
    }
}
