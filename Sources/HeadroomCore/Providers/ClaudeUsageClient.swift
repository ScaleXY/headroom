import Foundation
import HeadroomKit

/// Reads Claude limits from the OAuth usage endpoint (PLAN §5.1, §14.1). GET only.
public struct ClaudeUsageClient: Sendable {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
    static let betaHeader = "oauth-2025-04-20"

    var transport: any HTTPTransport = URLSessionTransport()
    var credentials: any ClaudeCredentialSource = ClaudeCredentialReader()
    let refresher: ClaudeRefresher?
    var clock: any ProviderClock = SystemClock()
    var accountKey: @Sendable () -> String? = ClaudeAccountKey.read
    var accountEmail: @Sendable () -> String? = ClaudeAccountKey.email

    /// One read. Refreshes through `claude -p /usage` at most once (and only when the throttle
    /// allows), then retries the API once. The `/usage` text is kept as a fallback reading.
    public func read(popoverOpen: Bool = false) async -> ProviderReadOutcome {
        var fallback: LimitReading?
        do {
            let key = accountKey()
            var creds = try await credentials.read()
            if creds.plan?.isEnterprise == true { throw ProviderFailure(.enterprise) }

            var response = HTTPResponse(status: 0, body: Data())
            var stale = creds.isExpired(at: clock.now), refreshed = false
            repeat {
                if stale {
                    refreshed = true
                    if case .ran(let output) = await refresher?.refreshIfAllowed(popoverOpen: popoverOpen) {
                        fallback = ClaudeUsageTextParser.parse(output, now: clock.now, plan: creds.plan, accountKey: key)
                        creds = (try? await credentials.read()) ?? creds
                    } else if response.status != 0 {
                        break // Refused, and there is no newer token to ask with.
                    }
                }
                let headers = [
                    "Authorization": "Bearer " + creds.accessToken, "anthropic-beta": Self.betaHeader,
                    "Accept": "application/json", "User-Agent": "Headroom/1.0",
                ]
                response = try await transport.get(Self.usageURL, headers: headers, timeout: 15)
                stale = !refreshed && [401, 403].contains(response.status)
            } while stale

            switch response.status {
            case 200:
                var reading = try ClaudeUsageParser.parse(response.body, fetchedAt: clock.now, plan: creds.plan, accountKey: key)
                if key != nil { reading.accountEmail = accountEmail() }
                return .success(reading)
            case 401, 403: throw ProviderFailure(.signedOut)
            case 429: throw ProviderFailure(.failed(reason: "Claude's usage service is rate limiting reads."))
            case 500...599: throw ProviderFailure(.outage(description: "Claude's usage service returned an error (HTTP \(response.status))."))
            default: throw ProviderFailure(.failed(reason: "Claude's usage service returned HTTP \(response.status)."))
            }
        } catch {
            let fault: Fault = switch error {
            case let failure as ProviderFailure: failure.fault
            case HTTPTransportError.offline: .offline
            case HTTPTransportError.timedOut: .failed(reason: "Claude's usage service timed out.")
            case HTTPTransportError.hostNotAllowed: .failed(reason: "Blocked a request outside the allowlist.")
            default: .failed(reason: "Couldn't reach Claude's usage service.")
            }
            return .failure(fault, fallback: fallback)
        }
    }
}

extension ClaudeUsageClient {
    public init(refreshedBy refresher: ClaudeRefresher?) { self.init(refresher: refresher) }
}
