import Foundation
import HeadroomKit

/// Reads Antigravity quota without starting a model turn.
public struct GeminiUsageClient: Sendable {
    var runner: any ProcessRunning = SystemProcessRunner()
    var clock: any ProviderClock = SystemClock()
    var home = FileManager.default.homeDirectoryForCurrentUser
    var temporaryDirectory = FileManager.default.temporaryDirectory
    let locateAgy: @Sendable () async -> String?

    public func read() async -> ProviderReadOutcome {
        guard let agy = await locateAgy() else { return .failure(.cliMissing) }
        do {
            let folder = try scratchDirectory("headroom-gemini", in: temporaryDirectory)
            let result = try await runner.run(agy, arguments: ["usage", "--json"], currentDirectory: folder, timeout: 30)
            if result.timedOut { return .failure(.failed(reason: "Antigravity didn't answer within 30 seconds.")) }
            var outcome = GeminiUsageParser.parse(result.stdout, fetchedAt: clock.now, stderr: result.stderr)
            // A full quota counts even when agy exits nonzero over a warning.
            if result.status != 0, outcome.reading == nil {
                return .failure(GeminiUsageParser.classifyFailure(stdout: result.stdout, stderr: result.stderr))
            }
            if outcome.reading != nil, let account = GeminiAccount.read(home: home) {
                outcome.reading?.accountKey = account.key
                outcome.reading?.accountEmail = account.email
            }
            return outcome
        } catch {
            return .failure(error is ProcessLaunchError ? .cliMissing : GeminiUsageParser.unreadable)
        }
    }
}

extension GeminiUsageClient {
    public init(locatedBy locate: @escaping @Sendable () async -> String?) { self.init(locateAgy: locate) }
}
