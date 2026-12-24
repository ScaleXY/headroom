import Foundation
import HeadroomKit

/// Service health from the provider's status page (PLAN §5.4). Optional; no identifiers sent.
public struct ServiceStatus: Sendable, Hashable {
    public enum Level: Int, Sendable, Comparable {
        case operational, degraded, partialOutage, majorOutage

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var level: Level
    /// "Claude Code partial outage (status.claude.com)". Nil when operational.
    public var description: String?

    public var isOutage: Bool { level >= .partialOutage }

    /// The fault the card shows during an outage.
    public var fault: Fault? { isOutage ? .outage(description: description ?? "Service outage.") : nil }
}

public enum StatusPage {
    public static func url(for provider: Provider) -> URL? {
        switch provider {
        case .claude: URL(string: "https://status.claude.com/api/v2/summary.json")
        case .codex: URL(string: "https://status.openai.com/api/v2/summary.json")
        case .gemini: nil
        }
    }

    /// What a component says of itself, and what the page's indicator says of them all.
    private static let statuses: [String: ServiceStatus.Level] = ["degraded_performance": .degraded, "partial_outage": .partialOutage, "major_outage": .majorOutage]
    private static let indicators: [String: ServiceStatus.Level] = ["minor": .degraded, "major": .partialOutage, "critical": .majorOutage]

    /// Parses a Statuspage-compatible `summary.json`. Claude: the "Claude Code" component.
    /// Codex: components whose name contains "Codex". Falls back to the page indicator.
    static func parse(_ data: Data, provider: Provider) -> ServiceStatus? {
        guard let host = url(for: provider)?.host, let root = jsonObject(data) else { return nil }
        let isClaude = provider == .claude
        let components = (root["components"] as? [[String: Any]] ?? []).filter {
            let name = ($0["name"] as? String ?? "").lowercased()
            return isClaude ? name == "claude code" : name.contains("codex")
        }
        let page = components.isEmpty
        let subject = isClaude ? (page ? "Claude" : "Claude Code") : (page ? "OpenAI" : "Codex")
        let words = page ? [(root["status"] as? [String: Any])?["indicator"]] : components.map { $0["status"] }
        let level = words.compactMap { ($0 as? String).flatMap { (page ? indicators : statuses)[$0] } }.max() ?? .operational
        let trouble: String? = switch level {
        case .operational: nil
        case .degraded: "degraded performance"
        case .partialOutage: "partial outage"
        case .majorOutage: "major outage"
        }
        return ServiceStatus(level: level, description: trouble.map { "\(subject) \($0) (\(host))" })
    }
}

public enum StatusClient {
    /// Nil when the status page couldn't be read; the app then shows no status line.
    public static func fetch(_ provider: Provider) async -> ServiceStatus? { await fetch(provider, get: HTTP.get) }

    static func fetch(_ provider: Provider, get: HTTPGet) async -> ServiceStatus? {
        guard let url = StatusPage.url(for: provider),
              let response = try? await get(url, ["Accept": "application/json"], 10), response.status == 200 else { return nil }
        return StatusPage.parse(response.body, provider: provider)
    }
}
