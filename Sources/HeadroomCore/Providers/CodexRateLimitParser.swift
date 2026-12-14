import Foundation
import HeadroomKit

/// What `account/read` says about the login.
public enum CodexAccountStatus: Sendable, Hashable {
    case chatgpt(planType: String?)
    /// An API key, or another provider's login: neither has plan limits.
    case apiKeyLogin
    /// No account. `requiresAuth` distinguishes signed out from a provider that needs no login.
    case none(requiresAuth: Bool)

    public var fault: Fault? {
        switch self {
        case .chatgpt(let plan): PlanCatalog.codex(planType: plan)?.isEnterprise == true ? .enterprise : nil
        case .apiKeyLogin: .apiKeyLogin
        case .none(let requiresAuth): requiresAuth ? .signedOut : nil
        }
    }
}

/// One metered window as Codex reports it, from the app-server or a session log.
private struct CodexWindow {
    var used: Double
    var minutes: Int?
    var resetsAt: Date?

    func limit(_ kind: LimitWindow.Kind, label: String? = nil) -> LimitWindow {
        var window = LimitWindow(kind, label: label, used: used / 100, resetsAt: resetsAt)
        window.duration = minutes.map { Double($0) * 60 }
        return window
    }

    /// The account's own windows: up to six hours is the session, anything else the week; the first of each.
    static func account(_ windows: [CodexWindow?]) -> [LimitWindow] {
        windows.compactMap(\.self).reduce(into: []) { out, w in
            let window = w.limit((w.minutes ?? .max) <= 360 ? .session : .weekly)
            if !out.contains(where: { $0.kind == window.kind }) { out.append(window) }
        }
    }
}

/// Parses app-server results (schema: `codex app-server generate-json-schema`, 0.163.0).
public enum CodexRateLimitParser {
    public static func account(_ result: [String: Any]) -> CodexAccountStatus {
        guard let account = result["account"] as? [String: Any], let type = account["type"] as? String else {
            return .none(requiresAuth: result["requiresOpenaiAuth"] as? Bool ?? true)
        }
        return type == "chatgpt" ? .chatgpt(planType: account["planType"] as? String) : .apiKeyLogin
    }

    /// The ChatGPT account's email from `account/read`, for labelling synced accounts.
    public static func email(_ result: [String: Any]) -> String? { nonEmpty((result["account"] as? [String: Any])?["email"]) }

    public static func rateLimits(_ result: [String: Any], fetchedAt: Date) throws(ProviderFailure) -> LimitReading {
        let byID = result["rateLimitsByLimitId"] as? [String: [String: Any]] ?? [:]
        guard let main = byID["codex"] ?? (result["rateLimits"] as? [String: Any]) else { throw ProviderFailure(.schemaDrift) }
        var windows = CodexWindow.account([window(main["primary"]), window(main["secondary"])])
        for (id, snapshot) in byID.sorted(by: { $0.key < $1.key }) where id != "codex" && id != main["limitId"] as? String {
            let longest = ["secondary", "primary"].compactMap { window(snapshot[$0]) }.max { ($0.minutes ?? 0) < ($1.minutes ?? 0) }
            let label = snapshot["limitName"] as? String ?? snapshot["normalModelSlug"] as? String ?? id
            if let longest { windows.append(longest.limit(.modelWeekly, label: label)) }
        }

        let summary = result["rateLimitResetCredits"] as? [String: Any]
        let credits = (summary?["credits"] as? [[String: Any]] ?? []).filter { $0["status"] as? String ?? "available" == "available" }
            .map { ResetCredit(expiresAt: epochDate($0["expiresAt"]), grantedAt: epochDate($0["grantedAt"]), title: $0["title"] as? String, count: 1) }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }

        return LimitReading(
            provider: .codex, fetchedAt: fetchedAt, source: .appServer, plan: PlanCatalog.codex(planType: main["planType"] as? String),
            windows: windows, resetCredits: credits, resetCreditsAvailable: (summary?["availableCount"] as? NSNumber)?.intValue,
            blockedReason: main["rateLimitReachedType"] as? String
                ?? (result["ordinaryUsageAllowed"] as? Bool == false ? "ordinary_usage_not_allowed" : nil),
            accountKey: nonEmpty(result["accountId"]).map { AccountKey.make(prefix: "codex", parts: [$0]) })
    }

    private static func window(_ value: Any?) -> CodexWindow? {
        guard let w = value as? [String: Any], let used = w["usedPercent"] as? NSNumber else { return nil }
        return CodexWindow(used: used.doubleValue, minutes: (w["windowDurationMins"] as? NSNumber)?.intValue, resetsAt: epochDate(w["resetsAt"]))
    }
}

extension PassiveCodexLimits {
    /// The log-carried limits as a reading stamped with the log line's time. Only `openai`-provider
    /// sessions are trusted (PLAN §5.2, §14.3); custom-provider sessions return nil.
    public func reading(accountKey: String?) -> LimitReading? {
        guard providerIsOpenAI else { return nil }
        let windows = [primary, secondary].map { $0.map { CodexWindow(used: $0.usedPercent, minutes: $0.windowMinutes, resetsAt: $0.resetsAt) } }
        return LimitReading(provider: .codex, fetchedAt: timestamp, source: .passiveLog, plan: PlanCatalog.codex(planType: planType),
                            windows: CodexWindow.account(windows), blockedReason: rateLimitReachedType, accountKey: accountKey)
    }
}
