import Foundation
import HeadroomKit

/// Reads Antigravity quota without starting a model turn.
public actor GeminiUsageClient {
    private let runner: any ProcessRunning
    private let clock: any ProviderClock
    private let home: URL
    private let temporaryDirectory: URL
    private let locateAgy: @Sendable () async -> String?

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
        let directory = temporaryDirectory.appendingPathComponent("headroom-gemini", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure(GeminiUsageParser.unreadable)
        }
        let result: ProcessResult
        do {
            result = try await runner.run(agy, arguments: ["usage", "--json"], currentDirectory: directory.path, timeout: 30)
        } catch is ProcessLaunchError {
            return .failure(.cliMissing)
        } catch {
            return .failure(GeminiUsageParser.unreadable)
        }
        if result.timedOut { return .failure(GeminiUsageParser.timedOut) }
        let outcome = GeminiUsageParser.parse(result.stdout, fetchedAt: clock.now, stderr: result.stderr)
        // A full quota counts even when agy exits nonzero over a warning.
        if result.status != 0, outcome.reading == nil {
            return .failure(GeminiUsageParser.classifyFailure(stdout: result.stdout, stderr: result.stderr))
        }
        guard var reading = outcome.reading, let account = GeminiAccount.read(home: home) else { return outcome }
        reading.accountKey = account.key
        reading.accountEmail = account.email
        return .success(reading)
    }
}
