import Foundation
import HeadroomKit
import Testing
@testable import HeadroomCore

@Suite struct GeminiProviderTests {
    let now = Date(timeIntervalSince1970: 1_796_294_794)
    let executable = "/test/agy"
    let verify: Fault = .failed(reason: "Google needs to verify your account. Run `agy` and follow its link.")

    func parse(_ fixture: String) -> ProviderReadOutcome {
        GeminiUsageParser.parse(Fixture.data("gemini/\(fixture)"), fetchedAt: now)
    }

    @Test func capturedQuotaHasTwoUnusedWindowsAndNoCaps() throws {
        let outcome = parse("usage-full-captured.json")
        let reading = try #require(outcome.reading)
        #expect(outcome.fault == nil)
        #expect(reading.provider == .gemini)
        #expect(reading.source == .cliUsage)
        #expect(reading.plan == nil)
        #expect(reading.fetchedAt == now)
        #expect(reading.weekly?.id == LimitWindow.weeklyID())
        #expect(reading.weekly?.used == 0)
        #expect(reading.weekly?.duration == TimeInterval(7 * 86400))
        #expect(reading.weekly?.resetsAt == ISODate.parse("2026-12-10T09:26:34Z"))
        #expect(reading.session?.id == LimitWindow.sessionID())
        #expect(reading.session?.used == 0)
        #expect(reading.session?.duration == TimeInterval(5 * 3600))
        #expect(reading.session?.resetsAt == ISODate.parse("2026-12-03T14:26:34Z"))
        #expect(reading.modelCaps.isEmpty)
    }

    @Test func usedSharedPoolAddsOnlyAWeeklyCap() throws {
        let reading = try #require(parse("usage-partial-synthetic.json").reading)
        #expect(reading.weekly?.used == 0.62)
        #expect(reading.session?.used == 0.9)
        let cap = try #require(reading.modelCaps.first)
        #expect(reading.windows.count == 3)
        #expect(cap.id == LimitWindow.modelID("Claude and GPT"))
        #expect(cap.label == "Claude and GPT")
        #expect(cap.used == 0.6)
        #expect(cap.isActive)
        #expect(cap.resetsAt == ISODate.parse("2026-12-10T11:26:34Z"))
    }

    @Test func weeklyOnlyUsesFallbacksAndTreatsEpochAsIdle() throws {
        let reading = try #require(parse("usage-weekly-synthetic.json").reading)
        #expect(reading.windows.count == 1)
        let weekly = try #require(reading.weekly)
        #expect(weekly.resetsAt == nil)
        #expect(weekly.used == 0)
        #expect(reading.session == nil)
    }

    @Test func invalidQuotaIsSchemaDrift() {
        #expect(GeminiUsageParser.parse(Data("not JSON".utf8), fetchedAt: now).fault == .schemaDrift)
        #expect(parse("usage-missing-groups-synthetic.json").fault == .schemaDrift)
        let noPrimary = Data(#"{"command":{"data":{"groups":[{"name":"Claude and GPT","buckets":[]}]}}}"#.utf8)
        #expect(GeminiUsageParser.parse(noPrimary, fetchedAt: now).fault == .schemaDrift)
        let noWeekly = Data(#"{"command":{"data":{"groups":[{"name":"Gemini","buckets":[{"window":"weekly","remaining_amount":10}]}]}}}"#.utf8)
        #expect(GeminiUsageParser.parse(noWeekly, fetchedAt: now).fault == .schemaDrift)
    }

    @Test func errorStatusIsClassifiedEvenWhenTheProcessSucceeds() {
        let outcome = parse("usage-error-synthetic.json")
        #expect(outcome.reading == nil)
        #expect(outcome.fault == .signedOut)
    }

    @Test func failureUsesBothStreamsAndChecksVerificationFirst() {
        let ineligible = Fixture.data("gemini/usage-ineligible-captured.txt")
        func classify(_ stdout: String, _ stderr: String = "") -> Fault {
            GeminiUsageParser.classifyFailure(stdout: Data(stdout.utf8), stderr: Data(stderr.utf8))
        }
        #expect(GeminiUsageParser.classifyFailure(stdout: ineligible, stderr: Data()) == verify)
        #expect(GeminiUsageParser.classifyFailure(stdout: Data("Not logged in".utf8), stderr: ineligible) == verify)
        #expect(classify("Using GEMINI_API_KEY") == .apiKeyLogin)
        #expect(classify("", "Quota isn't available for API key logins. See your key's usage in AI Studio.") == .apiKeyLogin)
        #expect(classify("", "dial tcp: no such host") == .offline)
        #expect(classify("", "couldn't authenticate: Post \"https://oauth2.googleapis.com/token\": context deadline exceeded") == .offline)
        #expect(classify("Welcome back! You are currently not signed in.") == .signedOut)
        #expect(classify("unknown error") == .failed(reason: "Antigravity couldn't read your quota."))
    }

    @Test func goUsageErrorsAndPanicsAreNotAPIKeyLogins() {
        // Go exits 2 for both; neither says anything about a key.
        let usage = Data("flag provided but not defined: -json\nUsage: agy usage [flags]".utf8)
        let panic = Data("panic: runtime error: index out of range\n\ngoroutine 1 [running]:".utf8)
        #expect(GeminiUsageParser.classifyFailure(stdout: Data(), stderr: usage) == .failed(reason: "Antigravity couldn't read your quota."))
        #expect(GeminiUsageParser.classifyFailure(stdout: Data(), stderr: panic) == .failed(reason: "Antigravity couldn't read your quota."))
    }

    @Test func errorBodiesAreClassifiedWhateverTheirStatusWord() {
        let failed = Data(#"{"status":"FAILED","error":"Sign in to Antigravity."}"#.utf8)
        #expect(GeminiUsageParser.parse(failed, fetchedAt: now).fault == .signedOut)
        let bare = Data(#"{"error":"Using GEMINI_API_KEY"}"#.utf8)
        #expect(GeminiUsageParser.parse(bare, fetchedAt: now).fault == .apiKeyLogin)
        let emptyError = Data(#"{"status":"SUCCESS","error":""}"#.utf8)
        #expect(GeminiUsageParser.parse(emptyError, fetchedAt: now).fault == .schemaDrift)
    }

    @Test func textAroundTheJSONIsIgnored() throws {
        var noisy = Data("A new version of agy is available. Run `agy update`.\n".utf8)
        noisy.append(Fixture.data("gemini/usage-full-captured.json"))
        noisy.append(Data("\n".utf8))
        let reading = try #require(GeminiUsageParser.parse(noisy, fetchedAt: now).reading)
        #expect(reading.windows.map(\.kind) == [.weekly, .session])
    }

    @Test func faultCopy() {
        #expect(Fault.signedOut.message(for: .gemini, lastGood: nil) == "Signed out of Antigravity. Run `agy` and sign in with your Google account.")
        #expect(Fault.cliMissing.message(for: .gemini, lastGood: nil) == "Antigravity CLI not found. Install it, or set its path in Settings.")
        #expect(Fault.apiKeyLogin.message(for: .gemini, lastGood: nil) == "Antigravity is using a Gemini API key, which has no plan limits.")
    }

    func temporaryHome() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("gemini-test-\(UUID().uuidString)", isDirectory: true)
    }

    func writeToken(home: URL, payload: [String: String]) throws {
        let directory = home.appendingPathComponent(".gemini", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let body = line(payload).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let file = line(["id_token": "e30.\(body).synthetic", "auth_method": "test",
                         "token": ["access_token": "fake-access-token", "refresh_token": "fake-refresh-token"]])
        try file.write(to: directory.appendingPathComponent("jetski-standalone-oauth-token"))
    }

    @Test func accountSurfacesOnlyIdentityClaimsAndHashesSubjectFirst() throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        #expect(GeminiAccount.read(home: home) == nil)
        try writeToken(home: home, payload: ["sub": "account-id", "email": "test@example.com", "name": "Synthetic"])
        let account = try #require(GeminiAccount.read(home: home))
        #expect(account.email == "test@example.com")
        #expect(account.sub == "account-id")
        #expect(account.key == AccountKey.make(prefix: "gemini", parts: ["account-id"]))
        #expect(Set(Mirror(reflecting: account).children.compactMap(\.label)) == ["email", "sub"])
        try writeToken(home: home, payload: ["email": "test@example.com"])
        #expect(GeminiAccount.read(home: home)?.key == AccountKey.make(prefix: "gemini", parts: ["test@example.com"]))
        try Data(#"{"id_token":"broken-jwt"}"#.utf8).write(to: home.appendingPathComponent(".gemini/jetski-standalone-oauth-token"))
        #expect(GeminiAccount.read(home: home) == nil)
    }

    @Test func clientReadsQuotaAndAttachesLocalIdentity() async throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        try writeToken(home: home, payload: ["sub": "account-id", "email": "test@example.com"])
        let runner = FakeRunner([executable: ProcessResult(status: 0, stdout: Fixture.data("gemini/usage-full-captured.json"))])
        let client = GeminiUsageClient(runner: runner, clock: FakeClock(now), home: home, temporaryDirectory: home) { executable }
        let outcome = await client.read()
        let reading = try #require(outcome.reading)
        #expect(runner.recorded == [.init(executable: executable, arguments: ["usage", "--json"])])
        #expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("headroom-gemini").path))
        #expect(reading.fetchedAt == now)
        #expect(reading.accountEmail == "test@example.com")
        #expect(reading.accountKey == AccountKey.make(prefix: "gemini", parts: ["account-id"]))
        try FileManager.default.removeItem(at: home.appendingPathComponent(".gemini"))
        let anonymous = try #require(await client.read().reading)
        #expect(anonymous.accountEmail == nil && anonymous.accountKey == nil)
    }

    @Test func clientKeepsAFullQuotaFromANonzeroExitAndClassifiesTheRest() async throws {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let warned = FakeRunner([executable: ProcessResult(status: 1, stdout: Fixture.data("gemini/usage-full-captured.json"),
                                                           stderr: Data("warning: couldn't write the update cache".utf8))])
        let reading = try #require(await GeminiUsageClient(runner: warned, home: home, temporaryDirectory: home) { executable }.read().reading)
        #expect(reading.windows.count == 2)
        let usage = FakeRunner([executable: ProcessResult(status: 2, stdout: Data(), stderr: Data("flag provided but not defined: -json".utf8))])
        #expect(await GeminiUsageClient(runner: usage, home: home, temporaryDirectory: home) { executable }.read().fault
            == .failed(reason: "Antigravity couldn't read your quota."))
        let key = FakeRunner([executable: ProcessResult(status: 2, stdout: Data("Usage isn't available with GEMINI_API_KEY.".utf8))])
        #expect(await GeminiUsageClient(runner: key, home: home, temporaryDirectory: home) { executable }.read().fault == .apiKeyLogin)
    }

    @Test func clientMapsTimeoutAndMissingCLI() async {
        let home = temporaryHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeRunner([executable: ProcessResult(status: 1, stdout: Data(), timedOut: true)])
        let missing = GeminiUsageClient(runner: runner, home: home, temporaryDirectory: home) { nil }
        #expect(await missing.read().fault == .cliMissing)
        #expect(runner.recorded.isEmpty)
        let slow = GeminiUsageClient(runner: runner, home: home, temporaryDirectory: home) { executable }
        #expect(await slow.read().fault == .failed(reason: "Antigravity didn't answer within 30 seconds."))
    }
}
