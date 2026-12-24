import Foundation
import HeadroomKit

/// Reads Antigravity quota without starting a model turn.
public enum GeminiUsageClient {
    public static func read(
        agy: String?, run: ProcessRunner = runProcess, now: @Sendable () -> Date = { Date() },
        home: URL = FileManager.default.homeDirectoryForCurrentUser, temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) async -> ProviderReadOutcome {
        guard let agy else { return .failure(.cliMissing) }
        do {
            let folder = try scratchDirectory("headroom-gemini", in: temporaryDirectory)
            let result = try await run(agy, ["usage", "--json"], folder, 30)
            if result.timedOut { return .failure(.failed(reason: "Antigravity didn't answer within 30 seconds.")) }
            var outcome = GeminiUsageParser.parse(result.stdout, fetchedAt: now(), stderr: result.stderr)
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
            return .failure(error as? Fault ?? GeminiUsageParser.unreadable)
        }
    }
}
