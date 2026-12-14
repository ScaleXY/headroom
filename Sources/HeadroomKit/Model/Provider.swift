import Foundation

/// The allowances Headroom tracks. Gemini is a Google AI plan, read through the Antigravity CLI (`agy`).
public enum Provider: String, Codable, CaseIterable, Sendable, Hashable, Comparable {
    case claude
    case codex
    case gemini

    public var displayName: String { rawValue.capitalized }

    /// Whether Headroom reads this provider's token logs, for Activity and cost at API rates.
    /// Antigravity keeps none it can price, so Gemini has limits but no Activity.
    public var hasActivity: Bool { self != .gemini }

    /// The mark's file in `assets/brand` (`BrandPaths.path(named:)`).
    public var markName: String { self == .codex ? "openai" : rawValue }

    public static func < (lhs: Provider, rhs: Provider) -> Bool { lhs.sortIndex < rhs.sortIndex }

    /// Its place in the order they are declared in.
    var sortIndex: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}
