import Foundation
import HeadroomKit

/// Parses account quota from `agy usage --json`.
public enum GeminiUsageParser {
    private struct Envelope: Decodable {
        struct Command: Decodable {
            struct Payload: Decodable { let groups: [Group] }
            let data: Payload
        }
        let command: Command
    }

    private struct Status: Decodable {
        let status: String?
        let error: String?
    }

    private struct Group: Decodable {
        let name: String?
        let buckets: [Bucket]

        func bucket(for window: String) -> Bucket? {
            buckets.first { $0.window == window && $0.remainingFraction != nil }
                ?? buckets.first {
                    $0.window != "weekly" && $0.window != "5h"
                        && $0.id?.lowercased().hasSuffix(window) == true && $0.remainingFraction != nil
                }
        }
    }

    private struct Bucket: Decodable {
        let id: String?
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?

        var resetsAt: Date? {
            // Dates before 2000 mark windows that haven't started.
            guard let date = resetTime.flatMap(ISODate.parse), date.timeIntervalSince1970 >= 946_684_800 else { return nil }
            return date
        }
    }

    static let unreadable: Fault = .failed(reason: "Antigravity couldn't read your quota.")
    static let timedOut: Fault = .failed(reason: "Antigravity didn't answer within 30 seconds.")

    public static func parse(_ data: Data, fetchedAt: Date, stderr: Data = Data()) -> ProviderReadOutcome {
        let body = jsonBody(data)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let groups = (try? decoder.decode(Envelope.self, from: body))?.command.data.groups ?? []
        guard let primary = groups.firstIndex(where: { $0.buckets.contains { $0.id?.lowercased().hasPrefix("gemini-") == true } })
                  ?? groups.firstIndex(where: { $0.name?.lowercased().contains("gemini") == true }),
              let weekly = groups[primary].bucket(for: "weekly"), let remaining = weekly.remainingFraction
        else {
            // An error body, whatever its status word, says why; anything else is a format change.
            if let status = try? decoder.decode(Status.self, from: body),
               status.error?.isEmpty == false || status.status.map({ $0.uppercased() != "SUCCESS" }) == true {
                return .failure(classifyFailure(stdout: data, stderr: stderr))
            }
            return .failure(.schemaDrift)
        }

        let week: TimeInterval = 7 * 86400
        var windows = [LimitWindow(id: LimitWindow.weeklyID(), kind: .weekly, used: 1 - remaining,
                                   resetsAt: weekly.resetsAt, duration: week)]
        if let session = groups[primary].bucket(for: "5h"), let remaining = session.remainingFraction {
            windows.append(LimitWindow(id: LimitWindow.sessionID(), kind: .session, used: 1 - remaining,
                                       resetsAt: session.resetsAt, duration: 5 * 3600))
        }
        for (index, group) in groups.enumerated() where index != primary {
            guard let name = group.name, let bucket = group.bucket(for: "weekly"), let remaining = bucket.remainingFraction else { continue }
            let reset = bucket.resetsAt
            guard reset != nil || remaining < 1 else { continue }
            let label = name.lowercased().hasSuffix(" models") ? String(name.dropLast(" models".count)) : name
            windows.append(LimitWindow(id: LimitWindow.modelID(label), kind: .modelWeekly, label: label,
                                       used: 1 - remaining, resetsAt: reset, duration: week, isActive: true))
        }
        return .success(LimitReading(provider: .gemini, fetchedAt: fetchedAt, source: .cliUsage, windows: windows))
    }

    public static func classifyFailure(stdout: Data, stderr: Data) -> Fault {
        let decoder = JSONDecoder()
        let message = [stdout, stderr].map { data in
            let error = (try? decoder.decode(Status.self, from: jsonBody(data)))?.error ?? ""
            return String(decoding: data, as: UTF8.self) + "\n" + error
        }.joined(separator: "\n").lowercased()
        if message.contains("eligib") || message.contains("verify your account") {
            return .failed(reason: "Google needs to verify your account. Run `agy` and follow its link.")
        }
        // Not the exit status: agy is a Go program, and Go exits 2 for usage errors and panics too.
        if ["api key", "api_key", "ai studio"].contains(where: message.contains) { return .apiKeyLogin }
        // Network before sign-in, so "couldn't authenticate: dial tcp …" reads as offline.
        if ["dial tcp", "no such host", "network is unreachable", "connection refused", "connection reset", "i/o timeout",
            "tls handshake timeout", "context deadline exceeded", "offline", "timed out"].contains(where: message.contains) {
            return .offline
        }
        if ["not signed in", "sign in", "signed out", "log in", "login", "not logged", "unauthenticated", "authenticat"]
            .contains(where: message.contains) {
            return .signedOut
        }
        return unreadable
    }

    /// The JSON object in agy's output, without a banner or warning printed around it.
    static func jsonBody(_ data: Data) -> Data {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")), let end = data.lastIndex(of: UInt8(ascii: "}")), start < end
        else { return data }
        return Data(data[start...end])
    }
}
