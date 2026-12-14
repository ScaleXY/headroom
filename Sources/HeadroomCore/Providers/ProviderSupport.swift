import CryptoKit
import Foundation
import HeadroomKit
import Synchronization

/// A read that fails throws the exact fault the card should name.
extension Fault: Error {}

/// What one limit read produced. A read can return a reading and a fault together, e.g. the
/// `claude -p /usage` text fallback after the API kept refusing the token.
public struct ProviderReadOutcome: Sendable, Hashable {
    public var reading: LimitReading?
    public var fault: Fault?

    static func success(_ reading: LimitReading) -> ProviderReadOutcome { .init(reading: reading) }
    static func failure(_ fault: Fault, fallback: LimitReading? = nil) -> ProviderReadOutcome {
        .init(reading: fallback, fault: fault)
    }
}

// MARK: - Values

/// Hashed account identities. Raw organization, account or ChatGPT IDs are never stored.
public enum AccountKey {
    public static func make(prefix: String, parts: [String]) -> String {
        let digest = SHA256.hash(data: Data(parts.joined(separator: ":").utf8))
        return prefix + "-" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

/// Parses the ISO 8601 shapes providers send, including microsecond fractions
/// (`2026-10-18T04:39:59.548985+00:00`) that `ISO8601DateFormatter` rejects.
enum ISODate {
    static func parse(_ string: String) -> Date? {
        guard string.prefixMatch(of: /\d{4}-\d\d-\d\d[T ]\d\d:\d\d:\d\d(\.\d*)?([Zz]|[+-]\d\d|\z)/) != nil else { return nil }
        var text = string
        return text.withUTF8(FastTimestamp.parse).map(Date.init(timeIntervalSince1970:))
    }
}

func jsonObject(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

/// A JSON value as text that says something.
func nonEmpty(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } }

/// A JSON number, read as seconds since 1970.
func epochDate(_ value: Any?) -> Date? { (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }

extension LimitWindow {
    /// A window with the id its kind implies and the conventional length (5 hours, or 7 days).
    init(_ kind: Kind, label: String? = nil, used: Double, resetsAt: Date?, isActive: Bool = true) {
        let id = switch kind {
        case .session: Self.sessionID()
        case .weekly: Self.weeklyID()
        case .modelWeekly: Self.modelID(label ?? "")
        }
        self.init(id: id, kind: kind, label: label, used: used, resetsAt: resetsAt, isActive: isActive)
        duration = effectiveDuration
    }
}

/// A folder of Headroom's own to start a provider's CLI in, so it never sees a project.
func scratchDirectory(_ name: String, in parent: URL = FileManager.default.temporaryDirectory) throws -> String {
    let folder = parent.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.path
}

// MARK: - Processes

public struct ProcessResult: Sendable, Hashable {
    public var status: Int32
    public var stdout: Data
    var stderr: Data = Data()
    var timedOut: Bool = false
}

/// Runs a short-lived child process: executable, arguments, folder to start in, timeout. A value, so tests never spawn anything.
public typealias ProcessRunner = @Sendable (String, [String], String?, TimeInterval) async throws -> ProcessResult

/// `Foundation.Process` with both pipes drained concurrently and a hard timeout. A command that can't be started throws `Fault.cliMissing`.
@Sendable public func runProcess(
    _ executable: String, _ arguments: [String], in currentDirectory: String?, timeout: TimeInterval
) async throws -> ProcessResult {
    try await withCheckedThrowingContinuation { continuation in
        let out = PipeDrain(), err = PipeDrain()
        let timedOut = Atomic(false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectory { process.currentDirectoryURL = URL(fileURLWithPath: currentDirectory) }
        process.standardOutput = out.pipe
        process.standardError = err.pipe
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { p in
            continuation.resume(returning: ProcessResult(status: p.terminationStatus, stdout: out.finish(), stderr: err.finish(),
                                                         timedOut: timedOut.load(ordering: .relaxed)))
        }
        do {
            try process.run()
        } catch {
            _ = (out.finish(), err.finish())
            return continuation.resume(throwing: Fault.cliMissing)
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
            guard process.isRunning else { return }
            timedOut.store(true, ordering: .relaxed)
            process.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

/// One of a child's output streams, collected as it arrives.
private final class PipeDrain: Sendable {
    let pipe = Pipe()
    private let collected = Mutex(Data())

    init() { pipe.fileHandleForReading.readabilityHandler = { _ in self.drain() } }

    /// Appends what is in the pipe now and never waits for more (the lock keeps this the only
    /// reader, so a read after `poll` can't block). Reading to the end of file instead would wait
    /// on any background job the child left holding the pipe (a daemon started from the login
    /// shell's profile), long after the child itself has exited, perhaps for ever.
    private func drain() {
        collected.withLock { data in
            var buffer = [UInt8](repeating: 0, count: 65536)
            var p = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
            while true {
                let ready = poll(&p, 1, 0)
                let n = ready > 0 ? read(p.fd, &buffer, buffer.count) : Int(ready)
                if n > 0 { data.append(buffer, count: n) } else if n == 0 || errno != EINTR { return }
            }
        }
    }

    /// The rest of what is there. Keeps no copy: the caller owns the only remaining buffer.
    func finish() -> Data {
        pipe.fileHandleForReading.readabilityHandler = nil
        drain()
        return collected.withLock { data in
            defer { data = Data() }
            return data
        }
    }
}

// MARK: - HTTP

/// The only hosts Headroom ever talks to (PLAN §10).
enum HostAllowlist {
    static let hosts: Set<String> = ["api.anthropic.com", "status.claude.com", "status.openai.com"]

    static func isAllowed(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return hosts.contains(host)
    }
}

struct HTTPResponse: Sendable, Hashable {
    var status: Int
    var body: Data
}

/// The URL is outside `HostAllowlist`: nothing was sent, or the answer is ignored.
struct BlockedHost: Error, Hashable {
    var host: String
}

/// GET-only HTTP: URL, headers, timeout. There is deliberately no way to send a body or another method.
typealias HTTPGet = @Sendable (URL, [String: String], TimeInterval) async throws -> HTTPResponse

enum HTTP {
    /// Ephemeral: no cookies, no cache, no credential storage, and a delegate that refuses redirects
    /// or challenges for any host outside the allowlist.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: AllowlistDelegate(), delegateQueue: nil)
    }()

    @Sendable static func get(_ url: URL, headers: [String: String], timeout: TimeInterval) async throws -> HTTPResponse {
        guard HostAllowlist.isAllowed(url) else { throw BlockedHost(host: url.host ?? url.absoluteString) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.allHTTPHeaderFields = headers
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard HostAllowlist.isAllowed(http.url) else { throw BlockedHost(host: http.url?.host ?? "") }
        return HTTPResponse(status: http.statusCode, body: data)
    }
}

/// Rejects any redirect or authentication challenge that leaves the allowlist.
final class AllowlistDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        HostAllowlist.isAllowed(request.url) ? request : nil
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        (HostAllowlist.hosts.contains(challenge.protectionSpace.host.lowercased()) ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
