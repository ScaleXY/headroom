import Foundation
import HeadroomKit

/// Parses `GET /api/oauth/usage?cedar_ember=1&skip_spend=1` (PLAN §14.1).
///
/// The generic `limits[]` array is the primary source and is classified on `kind`, never on a
/// label: `session`, `weekly_all`, `weekly_scoped`. Legacy keys (`five_hour`, `seven_day`,
/// `seven_day_opus`, `seven_day_sonnet`) fill in whatever `limits[]` lacks.
public enum ClaudeUsageParser {
    private static let legacyKeys: [(key: String, kind: LimitWindow.Kind, label: String?)] = [
        ("five_hour", .session, nil), ("seven_day", .weekly, nil),
        ("seven_day_opus", .modelWeekly, "Opus"), ("seven_day_sonnet", .modelWeekly, "Sonnet"),
    ]

    public static func parse(
        _ data: Data,
        fetchedAt: Date,
        plan: PlanInfo? = nil,
        accountKey: String? = nil
    ) throws(ProviderFailure) -> LimitReading {
        let root = jsonObject(data) ?? [:]
        let limits = root["limits"] as? [[String: Any]]
        guard limits != nil || root["five_hour"] != nil || root["seven_day"] != nil else { throw ProviderFailure(.schemaDrift) }

        var windows: [LimitWindow] = []
        /// The first window with an id stands, so the legacy keys only fill gaps.
        func add(_ window: LimitWindow) {
            if !windows.contains(where: { $0.id == window.id }) { windows.append(window) }
        }
        for entry in limits ?? [] {
            let label = scopeName(entry["scope"])
            let kind: LimitWindow.Kind
            switch entry["kind"] as? String {
            case "session": kind = .session
            case "weekly_all": kind = .weekly
            case "weekly_scoped" where label != nil: kind = .modelWeekly
            default: continue
            }
            add(LimitWindow(kind, label: kind == .modelWeekly ? label : nil, used: (number(entry["percent"]) ?? 0) / 100,
                            resetsAt: isoDate(entry["resets_at"]), isActive: entry["is_active"] as? Bool ?? true))
        }
        for (key, kind, label) in legacyKeys {
            guard let w = root[key] as? [String: Any], let percent = number(w["utilization"]) else { continue }
            let resetsAt = isoDate(w["resets_at"]) ?? number(w["resets_at"]).map(Date.init(timeIntervalSince1970:))
            add(LimitWindow(kind, label: label, used: percent / 100, resetsAt: resetsAt))
        }

        let credits = grants(root["cedar_ember"])
        return LimitReading(
            provider: .claude, fetchedAt: fetchedAt, source: .api, plan: plan, windows: windows, resetCredits: credits,
            resetCreditsAvailable: credits.isEmpty ? nil : credits.reduce(0) { $0 + $1.count }, accountKey: accountKey)
    }

    private static func scopeName(_ scope: Any?) -> String? {
        ["model", "surface"].lazy.compactMap { ((scope as? [String: Any])?[$0] as? [String: Any])?["display_name"] as? String }
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private static func grants(_ cedar: Any?) -> [ResetCredit] {
        ((cedar as? [String: Any])?["grants"] as? [[String: Any]] ?? []).compactMap { g in
            let left = Int(exactly: (number(g["resets_left"]) ?? 0).rounded(.towardZero)) ?? 0
            guard left > 0 else { return nil }
            return ResetCredit(expiresAt: isoDate(g["ends_at"]), grantedAt: isoDate(g["starts_at"]), title: nonEmpty(g["label"]), count: left)
        }
        .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    private static func isoDate(_ value: Any?) -> Date? { (value as? String).flatMap(ISODate.parse) }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber, !(n === kCFBooleanTrue || n === kCFBooleanFalse) { return n.doubleValue }
        return nil
    }
}

/// Parses the text `claude -p /usage` prints (the fallback reading, PLAN §5.1).
///
///     Current session: 51% used · resets Oct 18 at 10:10am (Asia/Calcutta)
///     Current week (all models): 18% used · resets Oct 21 at 6am (Asia/Calcutta)
///     Current week (Fable): 0% used · resets Oct 22 at 10:30pm (Asia/Calcutta)
public enum ClaudeUsageTextParser {
    public static func parse(_ text: String, now: Date, plan: PlanInfo? = nil, accountKey: String? = nil) -> LimitReading? {
        let windows = text.split(whereSeparator: \.isNewline).compactMap { window($0.trimmingCharacters(in: .whitespaces), now: now) }
        guard !windows.isEmpty else { return nil }
        return LimitReading(provider: .claude, fetchedAt: now, source: .cliText, plan: plan, windows: windows, accountKey: accountKey)
    }

    private static func window(_ line: String, now: Date) -> LimitWindow? {
        guard let m = line.wholeMatch(of: /Current (session|week(?: ?\(([^)]*).*)?):\s*(\S+)\s*% used(?:.*?resets (.*))?.*/),
              let percent = Double(m.3) else { return nil }
        let name = m.2.map { $0.trimmingCharacters(in: .whitespaces) } ?? "all models"
        let kind: LimitWindow.Kind = m.1 == "session" ? .session : name.lowercased() == "all models" ? .weekly : .modelWeekly
        return LimitWindow(kind, label: kind == .modelWeekly ? dropping(" only", from: name) : nil, used: percent / 100,
                           resetsAt: m.4.flatMap { resetDate(String($0), now: now) })
    }

    /// `Oct 18 at 10:10am (Asia/Calcutta)` or `10:10am (Asia/Calcutta)`.
    private static func resetDate(_ text: String, now: Date) -> Date? {
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard let m = text.wholeMatch(of: /\ *(?:([a-z]{3})\S* +(\d+)(?: .*)? at |.* at )? *(\d+)(?::(\d+))? *([ap]m)? *(?:\((.*)\).*)?/.ignoresCase()),
              let hour = Int(m.3), hour <= 24 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = m.6.map(String.init).flatMap { TimeZone(identifier: $0) ?? TimeZone(abbreviation: $0) } ?? .current
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        let month = m.1.flatMap { months.firstIndex(of: $0.lowercased()) }
        if let month { (parts.month, parts.day) = (month + 1, m.2.flatMap { Int($0) }) }
        parts.hour = m.5.map { hour % 12 + ($0.lowercased() == "pm" ? 12 : 0) } ?? hour
        parts.minute = m.4.flatMap { Int($0) } ?? 0
        guard let date = calendar.date(from: parts) else { return nil }
        // A reset is always ahead: roll into the next day (time only) or the next year.
        if month == nil { return date < now ? calendar.date(byAdding: .day, value: 1, to: date) : date }
        guard date < now.addingTimeInterval(-86400) else { return date }
        parts.year = parts.year.map { $0 + 1 }
        return calendar.date(from: parts)
    }
}

/// A limit's name without the word that says what it is ("Fable only", "Claude models").
func dropping(_ suffix: String, from name: String) -> String {
    name.lowercased().hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
}
