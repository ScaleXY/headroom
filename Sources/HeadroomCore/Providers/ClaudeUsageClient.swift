import Foundation
import HeadroomKit

/// Reads Claude limits from the OAuth usage endpoint (PLAN §5.1, §14.1). GET only.
public struct ClaudeUsageClient: Sendable {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
    static let betaHeader = "oauth-2025-04-20"

    let refresher: ClaudeRefresher?
    var get: HTTPGet = HTTP.get
    var credentials: @Sendable () async throws(Fault) -> ClaudeCredentials = { () async throws(Fault) in try await ClaudeCredentials.read() }
    var account: @Sendable () -> ClaudeAccount? = ClaudeAccount.read
    var now: @Sendable () -> Date = { Date() }

    /// One read. Refreshes through `claude -p /usage` at most once (and only when the throttle
    /// allows), then retries the API once. The `/usage` text is kept as a fallback reading.
    public func read(popoverOpen: Bool = false) async -> ProviderReadOutcome {
        var fallback: LimitReading?
        do {
            let account = account()
            var creds = try await credentials()
            if creds.plan?.isEnterprise == true { throw Fault.enterprise }

            var response = HTTPResponse(status: 0, body: Data())
            var stale = creds.isExpired(at: now()), refreshed = false
            repeat {
                if stale {
                    refreshed = true
                    if case .ran(let output) = await refresher?.refreshIfAllowed(popoverOpen: popoverOpen) {
                        fallback = ClaudeUsageTextParser.parse(output, now: now(), plan: creds.plan, accountKey: account?.key)
                        creds = (try? await credentials()) ?? creds
                    } else if response.status != 0 {
                        break // Refused, and there is no newer token to ask with.
                    }
                }
                let headers = [
                    "Authorization": "Bearer " + creds.accessToken, "anthropic-beta": Self.betaHeader,
                    "Accept": "application/json", "User-Agent": "Headroom/1.0",
                ]
                response = try await get(Self.usageURL, headers, 15)
                stale = !refreshed && [401, 403].contains(response.status)
            } while stale

            switch response.status {
            case 200:
                var reading = try ClaudeUsageParser.parse(response.body, fetchedAt: now(), plan: creds.plan, accountKey: account?.key)
                reading.accountEmail = account?.email
                return .success(reading)
            case 401, 403: throw Fault.signedOut
            case 429: throw Fault.failed(reason: "Claude's usage service is rate limiting reads.")
            case 500...599: throw Fault.outage(description: "Claude's usage service returned an error (HTTP \(response.status)).")
            default: throw Fault.failed(reason: "Claude's usage service returned HTTP \(response.status).")
            }
        } catch {
            let fault: Fault = switch error {
            case let fault as Fault: fault
            case URLError.notConnectedToInternet, URLError.networkConnectionLost, URLError.cannotFindHost, URLError.cannotConnectToHost,
                 URLError.dnsLookupFailed, URLError.dataNotAllowed, URLError.internationalRoamingOff: .offline
            case URLError.timedOut: .failed(reason: "Claude's usage service timed out.")
            case is BlockedHost: .failed(reason: "Blocked a request outside the allowlist.")
            default: .failed(reason: "Couldn't reach Claude's usage service.")
            }
            return .failure(fault, fallback: fallback)
        }
    }
}

extension ClaudeUsageClient {
    public init(refreshedBy refresher: ClaudeRefresher?) { self.init(refresher: refresher) }
}
