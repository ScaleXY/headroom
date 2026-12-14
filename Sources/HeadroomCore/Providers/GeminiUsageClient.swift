import Foundation
import HeadroomKit

/// Reads Antigravity quota without starting a model turn.
public actor GeminiUsageClient {
    let runner: any ProcessRunning
    let clock: any ProviderClock
    let home: URL
    let temporaryDirectory: URL
    let locateAgy: @Sendable () async -> String?

    public init(
        runner: any ProcessRunning = SystemProcessRunner(),
        clock: any ProviderClock = SystemClock(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        locateAgy: @escaping @Sendable () async -> String?
    ) {
        self.runner = runner
        self.clock = clock
        self.home = home
        self.temporaryDirectory = temporaryDirectory
        self.locateAgy = locateAgy
    }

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
