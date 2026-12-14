import Foundation
import HeadroomKit

/// Byte-pattern helpers shared by the parsers.
enum Bytes {
    @inline(__always) static func contains(_ p: UnsafePointer<UInt8>, _ n: Int, _ needle: StaticString) -> Bool {
        p.find(needle, to: n) != nil
    }

    /// A token count within what the ledger stores (`ContributionTable.Packed` keeps UInt32), so
    /// the sums over a line's counts can't overflow on a damaged number.
    @inline(__always) static func count(_ v: Int64?) -> Int64 {
        min(max(v ?? 0, 0), Int64(UInt32.max))
    }

    /// FNV-1a, 64 bits: stable across launches, unlike `Hasher`.
    static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
        bytes.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
    }

    static func lastPathComponent(_ path: String) -> String? {
        let trimmed = path.hasSuffix("/") ? path.dropLast() : path[...]
        let name = trimmed[(trimmed.lastIndex(of: "/").map(trimmed.index(after:)) ?? trimmed.startIndex)...]
        return name.isEmpty ? nil : String(name)
    }
}

// MARK: - Claude Code

/// Parses `~/.claude/projects/**/*.jsonl` assistant lines (PLAN §5.3, §14.3).
enum ClaudeLogParser {
    /// Returns the usage event on an assistant line, or nil for any other line.
    /// `fallbackKey` identifies keyless lines (their byte offset in the file).
    static func parse(_ p: UnsafePointer<UInt8>, _ n: Int, fallbackKey: @autoclosure () -> String) -> UsageEvent? {
        guard Bytes.contains(p, n, "\"usage\":{"), Bytes.contains(p, n, "\"type\":\"assistant\"") else { return nil }
        let s = JSONScan(p, n)
        var isAssistant = false
        var model: String?, messageID: String?, requestID: String?, cwd: String?
        var timestamp: Double?
        var usage: ByteSpan?
        guard s.members({ key, value in
            switch key {
            case "message":
                s.members(value) { key, value in
                    switch key {
                    case "model": model = s.string(value)
                    case "id": messageID = s.string(value)
                    case "usage": usage = value
                    default: break
                    }
                }
            case "type" where s.rawString(value) != nil: isAssistant = s.string(value, is: "assistant")
            case "requestId": requestID = s.string(value)
            case "timestamp": timestamp = s.time(value)
            case "cwd": cwd = s.string(value)
            default: break
            }
        }), isAssistant, let usage, let timestamp, let parsed = parseUsage(s, usage), parsed.tokens.total > 0 else { return nil }
        return UsageEvent(
            provider: .claude,
            timestamp: Date(timeIntervalSince1970: timestamp),
            model: model ?? "unknown",
            project: cwd.flatMap(Bytes.lastPathComponent),
            tokens: parsed.tokens,
            speed: parsed.speed,
            dedupeKey: messageID.map { id in requestID.map { id + ":" + $0 } ?? id } ?? fallbackKey()
        )
    }

    static func parseUsage(_ s: JSONScan, _ span: ByteSpan) -> (tokens: TokenCounts, speed: Speed)? {
        var input: Int64 = 0, creation: Int64 = 0, read: Int64 = 0, output: Int64 = 0
        var e5m: Int64?, e1h: Int64?
        var speed = Speed.standard
        guard s.members(span, { key, v in
            switch key {
            case "input_tokens": input = Bytes.count(s.int(v))
            case "cache_creation_input_tokens": creation = Bytes.count(s.int(v))
            case "cache_read_input_tokens": read = Bytes.count(s.int(v))
            case "output_tokens": output = Bytes.count(s.int(v))
            case "speed" where s.string(v, is: "fast"): speed = .fast
            case "cache_creation":
                s.members(v) { key, v in
                    switch key {
                    case "ephemeral_5m_input_tokens": e5m = s.int(v).map(Bytes.count)
                    case "ephemeral_1h_input_tokens": e1h = s.int(v).map(Bytes.count)
                    default: break
                    }
                }
            default: break
            }
        }) else { return nil }
        // Without the split, every creation token is a 5-minute write; with it, so are any the
        // split doesn't account for.
        let split = e5m != nil || e1h != nil
        let w1 = e1h ?? 0
        return (TokenCounts(newInput: input, cacheWrite5m: split ? max(e5m ?? 0, creation - w1) : creation, cacheWrite1h: w1,
                            cacheRead: read, output: output), speed)
    }
}

// MARK: - Codex

/// Passive `rate_limits` from a Codex `token_count` event (snake_case, PLAN §14.3).
/// Only readings from sessions on the built-in `openai` provider are trusted for limits.
public struct PassiveCodexLimits: Codable, Sendable, Hashable {
    public struct Window: Codable, Sendable, Hashable {
        public var usedPercent: Double
        public var windowMinutes: Int?
        public var resetsAt: Date?
    }

    public var timestamp: Date
    public var providerIsOpenAI: Bool
    public var limitID: String?
    public var primary: Window?
    public var secondary: Window?
    public var planType: String?
    public var rateLimitReachedType: String?
    public var hasCredits: Bool?
    public var unlimitedCredits: Bool?
    public var creditBalance: String?
}

/// Per-file state the Codex parser carries between appends. Persisted with the cursor.
public struct CodexFileState: Codable, Sendable, Hashable {
    public var model: String?
    public var project: String?
    public var provider: String?
    /// A `token_usage_record` has been seen: `token_count` usage is ignored from then on.
    public var sawRecord = false
    /// Legacy events emitted before the first record, retracted if a record appears.
    public var legacyKeys: [String] = []
    /// Last `total_token_usage` (input, cached, output) to skip unchanged legacy events.
    public var lastTotal: [Int64]?
    public var legacyCount = 0
}

/// What one Codex line contributed.
enum CodexLine {
    case none
    case event(UsageEvent)
    /// First record in a file that had already produced legacy events: retract those keys, then add.
    case eventRetracting(UsageEvent, [String])
    case limits(PassiveCodexLimits)
    /// Legacy token_count: an event and the passive limits it carried.
    case legacy(UsageEvent?, PassiveCodexLimits?)
}

/// Parses `~/.codex/sessions/**/rollout-*.jsonl` lines (PLAN §5.3, §14.3).
enum CodexLogParser {
    static func parse(_ p: UnsafePointer<UInt8>, _ n: Int, state: inout CodexFileState, fileKey: String) -> CodexLine {
        // Cheap rejection of the large response_item lines.
        let head = min(n, 160)
        let isRecord = Bytes.contains(p, head, "\"type\":\"token_usage_record\"")
        let isEvent = !isRecord && Bytes.contains(p, head, "\"type\":\"event_msg\"")
        let isMeta = !isRecord && !isEvent && Bytes.contains(p, head, "\"type\":\"session_meta\"")
        let isTurn = !isRecord && !isEvent && !isMeta && Bytes.contains(p, head, "\"type\":\"turn_context\"")
        guard isRecord || isEvent || isMeta || isTurn else { return .none }
        if isEvent && !Bytes.contains(p, n, "\"token_count\"") { return .none }

        let s = JSONScan(p, n)
        var timestamp: Double?
        var payload: ByteSpan?
        s.members { key, v in
            switch key {
            case "timestamp": timestamp = s.time(v)
            case "payload": payload = v
            default: break
            }
        }
        guard let payload else { return .none }

        if isMeta || isTurn {
            s.members(payload) { key, v in
                switch key {
                case "cwd" where isMeta: state.project = s.string(v).flatMap(Bytes.lastPathComponent)
                case "model_provider" where isMeta: state.provider = s.string(v)
                case "model" where isTurn: state.model = s.string(v) ?? state.model
                default: break
                }
            }
            return .none
        }
        guard let timestamp else { return .none }
        let date = Date(timeIntervalSince1970: timestamp)
        func usageEvent(_ tokens: TokenCounts, key: String) -> UsageEvent {
            UsageEvent(provider: .codex, timestamp: date, model: state.model ?? "unknown", project: state.project, tokens: tokens,
                       speed: .standard, dedupeKey: key)
        }

        var responseID: String?
        var usage: ByteSpan?, info: ByteSpan?, limitsSpan: ByteSpan?
        var isTokenCount = false
        s.members(payload) { key, v in
            switch key {
            case "response_id": responseID = s.string(v)
            case "usage": usage = v
            case "type" where s.rawString(v) != nil: isTokenCount = s.string(v, is: "token_count")
            case "info": info = s.isNull(v) ? nil : v
            case "rate_limits": limitsSpan = s.isNull(v) ? nil : v
            default: break
            }
        }
        if isRecord {
            guard let usage, let tokens = codexTokens(s, usage) else { return .none }
            let event = usageEvent(tokens, key: responseID.map { "R:" + $0 } ?? "R@\(fileKey):\(timestamp)")
            if !state.sawRecord {
                state.sawRecord = true
                let retract = state.legacyKeys
                state.legacyKeys = []
                if !retract.isEmpty { return .eventRetracting(event, retract) }
            }
            return .event(event)
        }

        // event_msg / token_count
        guard isTokenCount else { return .none }
        let limits = limitsSpan.flatMap { passiveLimits(s, $0, date: date, providerIsOpenAI: state.provider == "openai") }

        var legacy: UsageEvent?
        if !state.sawRecord, let info {
            var last: ByteSpan?, total: ByteSpan?
            s.members(info) { key, v in
                switch key {
                case "last_token_usage": last = v
                case "total_token_usage": total = v
                default: break
                }
            }
            let totalKey = total.flatMap { codexTotals(s, $0) }
            if let totalKey, totalKey == state.lastTotal {
                // Unchanged totals: a rate-limit-only update.
            } else if let last, let tokens = codexTokens(s, last), tokens.total > 0 {
                state.legacyCount += 1
                let key = "L:\(fileKey)#\(state.legacyCount)"
                state.legacyKeys.append(key)
                legacy = usageEvent(tokens, key: key)
            }
            if let totalKey { state.lastTotal = totalKey }
        }
        if legacy == nil, let limits { return .limits(limits) }
        return .legacy(legacy, limits)
    }

    static func codexTokens(_ s: JSONScan, _ span: ByteSpan) -> TokenCounts? {
        var input: Int64 = 0, cached: Int64 = 0, write: Int64 = 0, output: Int64 = 0
        guard s.members(span, { key, v in
            switch key {
            case "input_tokens": input = Bytes.count(s.int(v))
            case "cached_input_tokens": cached = Bytes.count(s.int(v))
            case "cache_write_input_tokens": write = Bytes.count(s.int(v))
            case "output_tokens": output = Bytes.count(s.int(v))
            default: break
            }
        }) else { return nil }
        return TokenCounts(newInput: max(input - cached - write, 0), cacheWrite5m: write, cacheRead: cached, output: output)
    }

    /// `[input, cached, output, total]` as the line has them.
    static func codexTotals(_ s: JSONScan, _ span: ByteSpan) -> [Int64]? {
        var totals: [Int64] = [0, 0, 0, 0]
        return s.members(span, { key, v in
            switch key {
            case "input_tokens": totals[0] = s.int(v) ?? 0
            case "cached_input_tokens": totals[1] = s.int(v) ?? 0
            case "output_tokens": totals[2] = s.int(v) ?? 0
            case "total_tokens": totals[3] = s.int(v) ?? 0
            default: break
            }
        }) ? totals : nil
    }

    static func passiveLimits(_ s: JSONScan, _ span: ByteSpan, date: Date, providerIsOpenAI: Bool) -> PassiveCodexLimits? {
        var out = PassiveCodexLimits(timestamp: date, providerIsOpenAI: providerIsOpenAI)
        func window(_ v: ByteSpan) -> PassiveCodexLimits.Window? {
            if s.isNull(v) { return nil }
            var used: Double?, minutes: Int?, resets: Date?
            s.members(v) { key, x in
                switch key {
                case "used_percent": used = s.double(x)
                case "window_minutes": minutes = s.int(x).map(Int.init)
                case "resets_at": resets = s.int(x).map { Date(timeIntervalSince1970: TimeInterval($0)) }
                default: break
                }
            }
            return used.map { PassiveCodexLimits.Window(usedPercent: $0, windowMinutes: minutes, resetsAt: resets) }
        }
        return s.members(span, { key, v in
            switch key {
            case "limit_id": out.limitID = s.string(v)
            case "primary": out.primary = window(v)
            case "secondary": out.secondary = window(v)
            case "plan_type": out.planType = s.string(v)
            case "rate_limit_reached_type": out.rateLimitReachedType = s.string(v)
            case "credits" where !s.isNull(v):
                s.members(v) { key, v in
                    switch key {
                    case "has_credits": out.hasCredits = s.bool(v)
                    case "unlimited": out.unlimitedCredits = s.bool(v)
                    case "balance": out.creditBalance = s.string(v)
                    default: break
                    }
                }
            default: break
            }
        }) ? out : nil
    }
}

extension PassiveCodexLimits {
    /// The log-carried limits as a reading. Only `openai`-provider sessions are trusted
    /// (PLAN §5.2); custom-provider sessions return nil.
    public func reading(accountKey: String?) -> LimitReading? {
        guard providerIsOpenAI else { return nil }
        func window(_ w: Window?) -> CodexPassiveRateLimits.Window? {
            w.map { .init(used_percent: $0.usedPercent, window_minutes: $0.windowMinutes, resets_at: $0.resetsAt.map { Int($0.timeIntervalSince1970) }) }
        }
        let raw = CodexPassiveRateLimits(limit_id: limitID, primary: window(primary), secondary: window(secondary),
                                         plan_type: planType, rate_limit_reached_type: rateLimitReachedType)
        return raw.reading(at: timestamp, accountKey: accountKey)
    }
}
