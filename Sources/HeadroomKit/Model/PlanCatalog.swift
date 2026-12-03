import Foundation

public enum GeminiPlan: String, CaseIterable, Codable, Sendable {
    case free
    case plus
    case pro
    case ultra5x = "ultra_5x"
    case ultra20x = "ultra_20x"

    public var title: String {
        switch self {
        case .free: "Free"
        case .plus: "Google AI Plus"
        case .pro: "Google AI Pro"
        case .ultra5x: "Google AI Ultra 5×"
        case .ultra20x: "Google AI Ultra 20×"
        }
    }
}

/// Maps raw plan identifiers to the plan pill and default monthly list price (PLAN §6, §14.4).
/// Prices are defaults only; Settings can override them.
public enum PlanCatalog {
    public static func gemini(_ plan: GeminiPlan?) -> PlanInfo? {
        guard let plan else { return nil }
        switch plan {
        case .free: return PlanInfo(raw: plan.rawValue, pill: "FREE", monthlyPriceUSD: 0)
        case .plus: return PlanInfo(raw: plan.rawValue, pill: "PLUS")
        case .pro: return PlanInfo(raw: plan.rawValue, pill: "PRO", monthlyPriceUSD: 19.99)
        case .ultra5x: return PlanInfo(raw: plan.rawValue, pill: "ULTRA 5×", monthlyPriceUSD: 99.99)
        case .ultra20x: return PlanInfo(raw: plan.rawValue, pill: "ULTRA 20×", monthlyPriceUSD: 199.99)
        }
    }

    public static func claude(subscriptionType: String?, rateLimitTier: String?) -> PlanInfo? {
        guard let raw = subscriptionType?.lowercased(), !raw.isEmpty else { return nil }
        let tier = rateLimitTier?.lowercased() ?? ""
        // The identifiers still say `max_20x` and `max_5x`; Anthropic sells those as Ultra and Max.
        let ultraTier = tier.contains("max_20x") || tier.contains("ultra")
        let premiumSeat = ultraTier || tier.contains("max_5x")
        switch raw {
        case "pro":
            return PlanInfo(raw: raw, tier: rateLimitTier, pill: "PRO", monthlyPriceUSD: 20)
        case "max", "max_5x", "max_20x", "ultra":
            let ultra = raw == "ultra" || raw == "max_20x" || (raw == "max" && ultraTier)
            return PlanInfo(raw: raw, tier: rateLimitTier, pill: ultra ? "ULTRA" : "MAX", monthlyPriceUSD: ultra ? 200 : 100)
        case "team":
            // Standard seats list at $25 a month, Premium seats at $125 (monthly billing).
            return PlanInfo(raw: raw, tier: rateLimitTier, pill: "TEAM", monthlyPriceUSD: premiumSeat ? 125 : 25)
        case "free":
            return PlanInfo(raw: raw, tier: rateLimitTier, pill: "FREE", monthlyPriceUSD: 0)
        default:
            if raw.hasPrefix("enterprise") {
                return PlanInfo(raw: raw, tier: rateLimitTier, pill: "ENTERPRISE", isEnterprise: true)
            }
            return PlanInfo(raw: raw, tier: rateLimitTier, pill: raw.uppercased().replacingOccurrences(of: "_", with: " "))
        }
    }

    /// A pill saved under an earlier name, as it reads today: Claude's `MAX 20×` is now `ULTRA` and
    /// `MAX 5×` is `MAX`. Past weeks compare pills through this, so a rename isn't a plan change.
    public static func currentPill(_ pill: String) -> String {
        switch pill {
        case "MAX 20×": "ULTRA"
        case "MAX 5×": "MAX"
        default: pill
        }
    }

    public static func codex(planType: String?) -> PlanInfo? {
        guard let raw = planType?.lowercased(), !raw.isEmpty, raw != "unknown" else { return nil }
        switch raw {
        case "free": return PlanInfo(raw: raw, pill: "FREE", monthlyPriceUSD: 0)
        case "go": return PlanInfo(raw: raw, pill: "GO", monthlyPriceUSD: 8)
        case "plus": return PlanInfo(raw: raw, pill: "PLUS", monthlyPriceUSD: 20)
        case "prolite": return PlanInfo(raw: raw, pill: "PRO", monthlyPriceUSD: 100)
        case "pro": return PlanInfo(raw: raw, pill: "PRO", monthlyPriceUSD: 200)
        case "promax": return PlanInfo(raw: raw, pill: "PRO MAX")
        case "team", "business", "self_serve_business_prolite", "self_serve_business_usage_based":
            return PlanInfo(raw: raw, pill: "BUSINESS", monthlyPriceUSD: 25)
        case "edu", "edu_plus", "edu_pro":
            return PlanInfo(raw: raw, pill: "EDU")
        default:
            if raw.hasPrefix("enterprise") || raw == "ent26" {
                return PlanInfo(raw: raw, pill: "ENTERPRISE", isEnterprise: true)
            }
            return PlanInfo(raw: raw, pill: raw.uppercased().replacingOccurrences(of: "_", with: " "))
        }
    }
}
