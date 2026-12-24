import Foundation
import HeadroomKit

enum Bytes {
    /// FNV-1a, 64 bits: stable across launches, unlike `Hasher`.
    static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
        bytes.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x0000_0100_0000_01B3 }
    }

    static func lastPathComponent(_ path: String) -> String? { path.split(separator: "/").last.map(String.init) }
}

/// What a log line gives the ledger.
enum LogItem: Sendable {
    case add(UsageEvent)
    case retract([String])
    case limits(PassiveCodexLimits)
}

// MARK: - Claude Code

/// Parses `~/.claude/projects/**/*.jsonl` assistant lines (PLAN §5.3, §14.3).
enum ClaudeLogParser {
    /// Returns the usage event on an assistant line, or nil for any other line.
    /// `fallbackKey` identifies keyless lines (their byte offset in the file).
    static func parse(_ p: UnsafePointer<UInt8>, _ n: Int, fallbackKey: @autoclosure () -> String) -> UsageEvent? {
        let line = JSONValue(p, n)
        guard line.contains("\"usage\":{"), line.contains("\"type\":\"assistant\"") else { return nil }
        let fields = line.object, message = fields["message"].object
        guard fields.isWhole, fields["type"] == "assistant", let timestamp = fields["timestamp"].time,
              let (tokens, speed) = usage(message), tokens.total > 0 else { return nil }
        return UsageEvent(provider: .claude, timestamp: Date(timeIntervalSince1970: timestamp), model: message["model"].string ?? "unknown",
                          project: fields["cwd"].string.flatMap(Bytes.lastPathComponent), tokens: tokens, speed: speed,
                          dedupeKey: key(fields, message) ?? fallbackKey())
    }

    /// What a reply's lines share: its message and request ids.
    static func key(_ fields: JSONObject, _ message: JSONObject) -> String? {
        message["id"].string.map { id in fields["requestId"].string.map { id + ":" + $0 } ?? id }
    }

    static func usage(_ message: JSONObject) -> (tokens: TokenCounts, speed: Speed)? {
        let usage = message["usage"].object, split = usage["cache_creation"].object
        guard usage.isWhole else { return nil }
        // Creation tokens the split doesn't account for are 5-minute writes: all of them without one.
        let hour = split["ephemeral_1h_input_tokens"].tokens
        let fiveMinutes = max(split["ephemeral_5m_input_tokens"].tokens, usage["cache_creation_input_tokens"].tokens - hour)
        return (TokenCounts(newInput: usage["input_tokens"].tokens, cacheWrite5m: fiveMinutes, cacheWrite1h: hour,
                            cacheRead: usage["cache_read_input_tokens"].tokens, output: usage["output_tokens"].tokens),
                usage["speed"] == "fast" ? .fast : .standard)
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

/// Parses `~/.codex/sessions/**/rollout-*.jsonl` lines (PLAN §5.3, §14.3).
enum CodexLogParser {
    static func parse(_ p: UnsafePointer<UInt8>, _ n: Int, state: inout CodexFileState, fileKey: String) -> [LogItem] {
        let line = JSONValue(p, n), head = line.prefix(160)
        // Cheap rejection of the large response_item lines.
        let isRecord = head.contains("\"type\":\"token_usage_record\"")
        guard isRecord || head.contains("\"type\":\"session_meta\"") || head.contains("\"type\":\"turn_context\"")
            || (head.contains("\"type\":\"event_msg\"") && line.contains("\"token_count\"")) else { return [] }
        let fields = line.object, payload = fields["payload"].object

        switch fields["type"] {
        case "session_meta":
            state.project = payload["cwd"].string.flatMap(Bytes.lastPathComponent) ?? state.project
            state.provider = payload["model_provider"].string ?? state.provider
            return []
        case "turn_context":
            state.model = payload["model"].string ?? state.model
            return []
        default:
            break
        }
        guard let timestamp = fields["timestamp"].time else { return [] }
        let date = Date(timeIntervalSince1970: timestamp)
        func add(_ tokens: TokenCounts, key: String) -> LogItem {
            .add(UsageEvent(provider: .codex, timestamp: date, model: state.model ?? "unknown", project: state.project, tokens: tokens,
                            speed: .standard, dedupeKey: key))
        }

        if isRecord {
            guard let tokens = tokens(payload["usage"]) else { return [] }
            let event = add(tokens, key: payload["response_id"].string.map { "R:" + $0 } ?? "R@\(fileKey):\(timestamp)")
            // The first record of a file that had already produced legacy events takes their place.
            defer { (state.sawRecord, state.legacyKeys) = (true, []) }
            return state.legacyKeys.isEmpty ? [event] : [.retract(state.legacyKeys), event]
        }

        guard payload["type"] == "token_count" else { return [] }
        var items: [LogItem] = []
        let info = payload["info"].object
        if !state.sawRecord {
            let total = totals(info["total_token_usage"])
            // Unchanged totals are a rate-limit-only update.
            if total == nil || total != state.lastTotal, let tokens = tokens(info["last_token_usage"]), tokens.total > 0 {
                state.legacyCount += 1
                state.legacyKeys.append("L:\(fileKey)#\(state.legacyCount)")
                items.append(add(tokens, key: state.legacyKeys.last!))
            }
            state.lastTotal = total ?? state.lastTotal
        }
        if let limits = limits(payload["rate_limits"].object, date: date, providerIsOpenAI: state.provider == "openai") { items.append(.limits(limits)) }
        return items
    }

    private static func tokens(_ value: JSONValue) -> TokenCounts? {
        let usage = value.object
        guard usage.isWhole else { return nil }
        let cached = usage["cached_input_tokens"].tokens, write = usage["cache_write_input_tokens"].tokens
        return TokenCounts(newInput: max(usage["input_tokens"].tokens - cached - write, 0), cacheWrite5m: write, cacheRead: cached,
                           output: usage["output_tokens"].tokens)
    }

    /// `[input, cached, output, total]` as the line has them.
    static func totals(_ value: JSONValue) -> [Int64]? {
        let usage = value.object, names: [StaticString] = ["input_tokens", "cached_input_tokens", "output_tokens", "total_tokens"]
        return usage.isWhole ? names.map { usage[$0].int ?? 0 } : nil
    }

    /// The tokens of a running total that weren't cache reads: input − cached + output. Wrapping: the
    /// totals are whatever the line holds, and a damaged number must not trap.
    static func freshTotal(_ value: JSONValue) -> Int64? { totals(value).map { max(0, $0[0] &- $0[1]) &+ $0[2] } }

    private static func limits(_ limits: JSONObject, date: Date, providerIsOpenAI: Bool) -> PassiveCodexLimits? {
        guard limits.isWhole else { return nil }
        func window(_ name: StaticString) -> PassiveCodexLimits.Window? {
            let window = limits[name].object
            return window["used_percent"].double.map {
                .init(usedPercent: $0, windowMinutes: window["window_minutes"].int.map(Int.init),
                      resetsAt: window["resets_at"].int.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            }
        }
        let credits = limits["credits"].object
        return PassiveCodexLimits(
            timestamp: date, providerIsOpenAI: providerIsOpenAI, limitID: limits["limit_id"].string,
            primary: window("primary"), secondary: window("secondary"), planType: limits["plan_type"].string,
            rateLimitReachedType: limits["rate_limit_reached_type"].string, hasCredits: credits["has_credits"].bool,
            unlimitedCredits: credits["unlimited"].bool, creditBalance: credits["balance"].string)
    }
}
