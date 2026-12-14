import Foundation

// Synced payloads decode leniently: a field that's missing, or no longer parses, reads as its
// type's unset value, so payloads from older and newer apps still read.

/// A type with a value that stands for "nothing was sent".
public protocol Unsettable: Codable, Hashable {
    static var unset: Self { get }
}

extension Unsettable where Self: Numeric { public static var unset: Self { 0 } }
extension Int: Unsettable {}
extension Int64: Unsettable {}
extension Double: Unsettable {}
extension Date: Unsettable { public static var unset: Date { .distantPast } }
extension Bool: Unsettable { public static var unset: Bool { false } }
extension Optional: Unsettable where Wrapped: Codable & Hashable { public static var unset: Self { nil } }
extension Array: Unsettable where Element: Codable & Hashable { public static var unset: Self { [] } }
extension Set: Unsettable where Element: Codable { public static var unset: Self { [] } }
extension Dictionary: Unsettable where Key: Codable, Value: Codable & Hashable { public static var unset: Self { [:] } }

/// A payload field that's always written, and reads as unset when it can't be read.
@propertyWrapper public struct Lenient<Value: Unsettable>: Codable, Hashable {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

/// A lenient field that's written only when it's set: a payload with nothing new to say keeps the
/// bytes it had before the field existed.
@propertyWrapper public struct Omitted<Value: Unsettable>: Codable, Hashable {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

extension Lenient: Sendable where Value: Sendable {}
extension Omitted: Sendable where Value: Sendable {}

// What synthesized `Codable` calls for the fields above. A list keeps the elements that parse, and
// a series of numbers doesn't (it would fall out of step with its times); a count is never negative.
extension KeyedDecodingContainer {
    public func decode<T>(_: Lenient<T>.Type, forKey key: Key) -> Lenient<T> { Lenient(wrappedValue: lenient(key, .unset)) }
    public func decode<T>(_: Lenient<[T]>.Type, forKey key: Key) -> Lenient<[T]> { Lenient(wrappedValue: lenientArray(key)) }
    public func decode(_: Lenient<[Double]>.Type, forKey key: Key) -> Lenient<[Double]> { Lenient(wrappedValue: lenient(key, [])) }
    public func decode(_: Lenient<Int>.Type, forKey key: Key) -> Lenient<Int> { Lenient(wrappedValue: max(0, lenient(key, 0))) }
    public func decode(_: Omitted<Int>.Type, forKey key: Key) -> Omitted<Int> { Omitted(wrappedValue: max(0, lenient(key, 0))) }
    public func decode<T>(_: Omitted<T>.Type, forKey key: Key) -> Omitted<T> { Omitted(wrappedValue: lenient(key, .unset)) }
    public func decode<T>(_: Omitted<[T]>.Type, forKey key: Key) -> Omitted<[T]> { Omitted(wrappedValue: lenientArray(key)) }
    public func decode<T>(_: Omitted<[T]?>.Type, forKey key: Key) -> Omitted<[T]?> {
        Omitted(wrappedValue: contains(key) ? lenientArray(key) : nil)
    }

    /// The value at `key`, or `fallback` when it's missing or doesn't parse.
    public func lenient<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
    }

    /// The elements at `key` that parse, skipping any that don't.
    public func lenientArray<T: Decodable>(_ key: Key) -> [T] {
        guard var items = try? nestedUnkeyedContainer(forKey: key) else { return [] }
        var out: [T] = []
        while !items.isAtEnd {
            if let item = try? items.decode(T.self) { out.append(item) } else { _ = try? items.decode(Skip.self) }
        }
        return out
    }
}

extension KeyedEncodingContainer {
    public mutating func encode<T>(_ field: Lenient<T>, forKey key: Key) throws { try encode(field.wrappedValue, forKey: key) }
    public mutating func encode<T>(_ field: Omitted<T>, forKey key: Key) throws {
        if field.wrappedValue != .unset { try encode(field.wrappedValue, forKey: key) }
    }
}

/// Consumes one element of any shape.
private struct Skip: Decodable {
    init(from decoder: Decoder) throws {}
}
