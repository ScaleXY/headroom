import Foundation

/// The allowances Headroom tracks. Gemini is a Google AI plan, read through the Antigravity CLI (`agy`).
public enum Provider: String, Codable, CaseIterable, Sendable, Hashable, Comparable {
    case claude
    case codex
    case gemini

    public var displayName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }

    /// Whether Headroom reads this provider's token logs, for Activity and cost at API rates.
    /// Antigravity keeps none it can price, so Gemini has limits but no Activity.
    public var hasActivity: Bool {
        switch self {
        case .claude, .codex: true
        case .gemini: false
        }
    }

    /// The mark's file in `assets/brand` (`BrandPaths.path(named:)`).
    public var markName: String {
        switch self {
        case .claude: "claude"
        case .codex: "openai"
        case .gemini: "gemini"
        }
    }

    public static func < (lhs: Provider, rhs: Provider) -> Bool {
        lhs.sortIndex < rhs.sortIndex
    }

    private var sortIndex: Int {
        switch self {
        case .claude: 0
        case .codex: 1
        case .gemini: 2
        }
    }
}
