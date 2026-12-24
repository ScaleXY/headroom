import Foundation
import HeadroomKit

/// The four fields Headroom copies out of Claude Code's Keychain item. The refresh token is not
/// one of them: there is no field for it, so it can never be stored (PLAN §10).
public struct ClaudeCredentials: Sendable, CustomStringConvertible {
    let accessToken: String
    let expiresAt: Date?
    let subscriptionType: String?
    let rateLimitTier: String?

    func isExpired(at now: Date, margin: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) < margin
    }

    var plan: PlanInfo? { PlanCatalog.claude(subscriptionType: subscriptionType, rateLimitTier: rateLimitTier) }

    /// Never prints the token (`debugPrint` and `String(reflecting:)` use this too).
    public var description: String {
        "ClaudeCredentials(token: <redacted>, subscriptionType: \(subscriptionType ?? "nil"), rateLimitTier: \(rateLimitTier ?? "nil"))"
    }
}

/// The exact, only `security` invocation Headroom makes: a read of Claude Code's item through
/// Apple's tool, which is already on the item's access list, so there is no Keychain prompt.
enum SecurityCommand {
    static let executable = "/usr/bin/security"
    static let service = "Claude Code-credentials"
    static let arguments: [String] = ["find-generic-password", "-s", service, "-w"]
    /// `security` exits 44 when the item does not exist.
    static let itemNotFoundStatus: Int32 = 44
}

extension ClaudeCredentials {
    /// Reads Claude Code's Keychain item via `/usr/bin/security`, parses it in memory, copies four
    /// fields and zeroes the raw buffer. The item also holds MCP OAuth tokens; none are kept.
    public static func read(run: ProcessRunner = runProcess) async throws(Fault) -> Self {
        guard var result = try? await run(SecurityCommand.executable, SecurityCommand.arguments, nil, 10) else {
            throw .failed(reason: "Couldn't read Claude Code's Keychain item.")
        }
        // Take the buffer out of `result`: while both hold it, zeroing `raw` zeroes a copy.
        var raw = result.stdout
        result.stdout = Data()
        defer { raw.resetBytes(in: 0..<raw.count) }
        switch result.status {
        case SecurityCommand.itemNotFoundStatus: throw .signedOut
        case 0: return try parse(raw)
        default: throw .failed(reason: "Keychain access to Claude Code's credentials was refused.")
        }
    }

    /// Copies `accessToken`, `expiresAt`, `subscriptionType` and `rateLimitTier`; nothing else.
    static func parse(_ raw: Data) throws(Fault) -> Self {
        guard let oauth = jsonObject(raw)?["claudeAiOauth"] as? [String: Any], let token = nonEmpty(oauth["accessToken"])
        else { throw .signedOut }
        return Self(
            accessToken: token,
            expiresAt: (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) },
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String
        )
    }
}

/// The signed-in account in `~/.claude.json`: a hash of its organization + account UUIDs for keying
/// state, and its email for labelling synced accounts.
struct ClaudeAccount: Sendable, Hashable {
    var key: String
    var email: String?

    @Sendable static func read() -> Self? { FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude.json").flatMap(parse) }

    static func parse(_ config: Data) -> Self? {
        let account = jsonObject(config)?["oauthAccount"] as? [String: Any]
        let ids = ["organizationUuid", "accountUuid"].map { account?[$0] as? String ?? "" }
        return ids == ["", ""] ? nil : Self(key: AccountKey.make(prefix: "claude", parts: ids), email: nonEmpty(account?["emailAddress"]))
    }
}

/// The exact, only `claude` invocation Headroom makes (PLAN §5.1). `/usage` is a local command:
/// it sends no prompt, uses no tokens and leaves no session behind (verified in Phase 0). Claude
/// Code refreshes its own credentials when it starts; Headroom never does.
enum ClaudeUsageCommand {
    static let arguments: [String] = [
        "-p", "/usage",
        "--no-session-persistence",
        "--strict-mcp-config",
        "--settings", #"{"disableAllHooks":true}"#,
    ]
}

/// Runs `claude -p /usage …` at most every 30 minutes while the popover is open and every
/// 2 hours otherwise, because it starts Claude Code itself (~500 MB for a few seconds).
public actor ClaudeRefresher {
    private let run: ProcessRunner
    private let locateClaude: @Sendable () async -> String?
    private let now: @Sendable () -> Date
    /// When `claude -p /usage` last ran (persisted so the throttle survives restarts).
    public private(set) var lastRun: Date?

    public init(
        run: @escaping ProcessRunner = runProcess, now: @escaping @Sendable () -> Date = { Date() }, lastRun: Date? = nil,
        locateClaude: @escaping @Sendable () async -> String?
    ) {
        (self.run, self.now, self.lastRun, self.locateClaude) = (run, now, lastRun, locateClaude)
    }

    enum Outcome: Sendable, Hashable {
        case ran(output: String)
        case throttled
        case cliMissing
        case failed
    }

    func canRun(popoverOpen: Bool) -> Bool {
        lastRun.map { now().timeIntervalSince($0) >= (popoverOpen ? 30 * 60 : 2 * 3600) } ?? true
    }

    func refreshIfAllowed(popoverOpen: Bool) async -> Outcome {
        guard canRun(popoverOpen: popoverOpen) else { return .throttled }
        guard let claude = await locateClaude() else { return .cliMissing }
        // Locating suspends: another caller may have started the run meanwhile.
        guard canRun(popoverOpen: popoverOpen) else { return .throttled }
        lastRun = now()
        guard let folder = try? scratchDirectory("headroom-usage"),
              let result = try? await run(claude, ClaudeUsageCommand.arguments, folder, 60),
              result.status == 0, !result.timedOut
        else { return .failed }
        return .ran(output: String(decoding: result.stdout, as: UTF8.self))
    }
}
