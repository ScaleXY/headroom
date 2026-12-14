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

protocol ClaudeCredentialSource: Sendable {
    func read() async throws(ProviderFailure) -> ClaudeCredentials
}

/// Reads Claude Code's Keychain item via `/usr/bin/security`, parses it in memory, copies four
/// fields and zeroes the raw buffer. The item also holds MCP OAuth tokens; none are kept.
public struct ClaudeCredentialReader: ClaudeCredentialSource {
    public static let live = ClaudeCredentialReader()
    var runner: any ProcessRunning = SystemProcessRunner()

    public func read() async throws(ProviderFailure) -> ClaudeCredentials {
        var result: ProcessResult
        do {
            result = try await runner.run(SecurityCommand.executable, arguments: SecurityCommand.arguments,
                                          currentDirectory: nil, timeout: 10)
        } catch {
            throw ProviderFailure(.failed(reason: "Couldn't read Claude Code's Keychain item."))
        }
        // Take the buffer out of `result`: while both hold it, zeroing `raw` zeroes a copy.
        var raw = result.stdout
        result.stdout = Data()
        defer { raw.resetBytes(in: 0..<raw.count) }
        if result.status == SecurityCommand.itemNotFoundStatus || (result.status == 0 && raw.isEmpty) {
            throw ProviderFailure(.signedOut)
        }
        guard result.status == 0 else {
            throw ProviderFailure(.failed(reason: "Keychain access to Claude Code's credentials was refused."))
        }
        return try Self.parse(raw)
    }

    /// Copies `accessToken`, `expiresAt`, `subscriptionType` and `rateLimitTier`; nothing else.
    static func parse(_ raw: Data) throws(ProviderFailure) -> ClaudeCredentials {
        guard let oauth = jsonObject(raw)?["claudeAiOauth"] as? [String: Any], let token = nonEmpty(oauth["accessToken"])
        else { throw ProviderFailure(.signedOut) }
        return ClaudeCredentials(
            accessToken: token,
            expiresAt: (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) },
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String
        )
    }
}

/// The signed-in account in `~/.claude.json`: a hash of its organization + account UUIDs for keying
/// state, and its email for labelling synced accounts.
enum ClaudeAccountKey {
    static func read() -> String? { config().flatMap(parse) }
    static func email() -> String? { config().flatMap(parseEmail) }

    private static func config() -> Data? { FileManager.default.contents(atPath: NSHomeDirectory() + "/.claude.json") }
    private static func account(_ data: Data) -> [String: Any]? { jsonObject(data)?["oauthAccount"] as? [String: Any] }

    static func parse(_ data: Data) -> String? {
        let account = account(data)
        let ids = ["organizationUuid", "accountUuid"].map { account?[$0] as? String ?? "" }
        return ids == ["", ""] ? nil : AccountKey.make(prefix: "claude", parts: ids)
    }

    static func parseEmail(_ data: Data) -> String? { nonEmpty(account(data)?["emailAddress"]) }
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
    let runner: any ProcessRunning
    let locateClaude: @Sendable () async -> String?
    let clock: any ProviderClock
    /// When `claude -p /usage` last ran (persisted so the throttle survives restarts).
    public private(set) var lastRun: Date?

    init(runner: any ProcessRunning, clock: any ProviderClock, lastRun: Date? = nil, locateClaude: @escaping @Sendable () async -> String?) {
        (self.runner, self.clock, self.lastRun, self.locateClaude) = (runner, clock, lastRun, locateClaude)
    }

    public init(lastRun: Date?, locateClaude: @escaping @Sendable () async -> String?) {
        self.init(runner: SystemProcessRunner(), clock: SystemClock(), lastRun: lastRun, locateClaude: locateClaude)
    }

    enum Outcome: Sendable, Hashable {
        case ran(output: String)
        case throttled
        case cliMissing
        case failed
    }

    func canRun(popoverOpen: Bool) -> Bool {
        lastRun.map { clock.now.timeIntervalSince($0) >= (popoverOpen ? 30 * 60 : 2 * 3600) } ?? true
    }

    func refreshIfAllowed(popoverOpen: Bool) async -> Outcome {
        guard canRun(popoverOpen: popoverOpen) else { return .throttled }
        guard let claude = await locateClaude() else { return .cliMissing }
        // Locating suspends: another caller may have started the run meanwhile.
        guard canRun(popoverOpen: popoverOpen) else { return .throttled }
        lastRun = clock.now
        guard let folder = try? scratchDirectory("headroom-usage"),
              let result = try? await runner.run(claude, arguments: ClaudeUsageCommand.arguments, currentDirectory: folder, timeout: 60),
              result.status == 0, !result.timedOut
        else { return .failed }
        return .ran(output: String(decoding: result.stdout, as: UTF8.self))
    }
}
