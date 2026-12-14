import Foundation
import HeadroomKit

/// Reads Codex limits through `codex app-server` with only the three allowlisted methods
/// (PLAN §5.2, §14.2). Reuses the user's running daemon through `app-server proxy` when it is
/// listening; otherwise spawns an isolated server and ends it when the read is done.
public actor CodexAppServerClient {
    let factory: any CodexChannelFactory
    let daemon: any CodexDaemonProbe
    let locateCodex: @Sendable () async -> String?
    let clock: any ProviderClock
    let timeout: Duration

    public init(
        factory: any CodexChannelFactory = ProcessChannelFactory(),
        daemon: any CodexDaemonProbe = UnixSocketDaemonProbe(),
        clock: any ProviderClock = SystemClock(),
        timeout: Duration = .seconds(10),
        locateCodex: @escaping @Sendable () async -> String?
    ) {
        self.factory = factory
        self.daemon = daemon
        self.clock = clock
        self.timeout = timeout
        self.locateCodex = locateCodex
    }

    public func read() async -> ProviderReadOutcome {
        guard let codex = await locateCodex(), let folder = try? scratchDirectory("headroom-codex") else { return .failure(.cliMissing) }
        if daemon.isDaemonListening() {
            let outcome = await session(.proxy(codex: codex, workingDirectory: folder))
            // The proxy may have lost its server: only then ask one of Headroom's own.
            guard case .failed? = outcome.fault else { return outcome }
        }
        return await session(.spawn(codex: codex, workingDirectory: folder))
    }

    private func session(_ launch: CodexLaunch) async -> ProviderReadOutcome {
        guard let channel = try? await factory.open(launch) else { return .failure(.cliMissing) }
        let result = await withTaskGroup(of: ProviderReadOutcome?.self) { [clock, timeout] group in
            group.addTask { await Self.exchange(channel, clock: clock) }
            group.addTask {
                do { try await Task.sleep(for: timeout) } catch { return nil }
                // Unblocks a pending read so the exchange task finishes and the group can return.
                await channel.close()
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        await channel.close()
        return result ?? .failure(.failed(reason: "Codex didn't answer within \(Self.spoken(timeout))."))
    }

    /// "10 seconds", or "150 ms" under a second: the limit this read actually had.
    static func spoken(_ d: Duration) -> String {
        let s = d / .seconds(1)
        if s < 1 { return "\(Int((s * 1000).rounded())) ms" }
        let n = Int(s.rounded())
        return n == 1 ? "1 second" : "\(n) seconds"
    }

    private static func exchange(_ channel: any JSONLineChannel, clock: any ProviderClock) async -> ProviderReadOutcome {
        /// Reads lines until the response with `id`, skipping notifications and server requests.
        func request(_ method: CodexMethod, id: Int) async throws -> [String: Any] {
            try await channel.send(CodexRequest.encode(method, id: id))
            while let line = try await channel.nextLine() {
                if let reply = jsonObject(line), reply["method"] == nil, (reply["id"] as? NSNumber)?.intValue == id { return reply }
            }
            throw ProviderFailure(.failed(reason: "Codex app-server " + (method == .initialize ? "didn't start." : "closed early.")))
        }
        do {
            _ = try await request(.initialize, id: 1)
            try await channel.send(CodexRequest.encode(.initialized))
            let login = try await request(.accountRead, id: 2)
            let account = login["result"] as? [String: Any]
            if account == nil, login["error"] != nil { return .failure(.signedOut) }
            if let fault = account.flatMap({ CodexRateLimitParser.account($0).fault }) { return .failure(fault) }

            let limits = try await request(.rateLimitsRead, id: 3)
            if let result = limits["result"] as? [String: Any] {
                var reading = try CodexRateLimitParser.rateLimits(result, fetchedAt: clock.now)
                reading.accountEmail = account.flatMap(CodexRateLimitParser.email)
                return .success(reading)
            }
            let message = ((limits["error"] as? [String: Any])?["message"] as? String ?? "").lowercased()
            let signedOut = ["auth", "login", "401"].contains(where: message.contains)
            return .failure(signedOut ? .signedOut : .failed(reason: "Codex couldn't read rate limits."))
        } catch {
            return .failure((error as? ProviderFailure)?.fault ?? .failed(reason: "Lost the connection to Codex app-server."))
        }
    }
}
