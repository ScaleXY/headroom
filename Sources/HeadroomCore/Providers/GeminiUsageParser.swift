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
        struct Bucket: Decodable {
            let id: String?
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
        }

        let name: String?
        let buckets: [Bucket]

        func window(_ kind: LimitWindow.Kind, label: String? = nil) -> LimitWindow? {
            let length = kind == .session ? "5h" : "weekly"
            let known = buckets.filter { $0.remainingFraction != nil }
            guard let bucket = known.first(where: { $0.window == length })
                    ?? known.first(where: { !["weekly", "5h"].contains($0.window) && $0.id?.lowercased().hasSuffix(length) == true }),
                  let remaining = bucket.remainingFraction else { return nil }
            // Dates before 2000 mark windows that haven't started.
            let resetsAt = bucket.resetTime.flatMap(ISODate.parse).flatMap { $0.timeIntervalSince1970 < 946_684_800 ? nil : $0 }
            return LimitWindow(kind, label: label, used: 1 - remaining, resetsAt: resetsAt)
        }
    }

    static let unreadable: Fault = .failed(reason: "Antigravity couldn't read your quota.")

    public static func parse(_ data: Data, fetchedAt: Date, stderr: Data = Data()) -> ProviderReadOutcome {
        let body = jsonBody(data)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var groups = (try? decoder.decode(Envelope.self, from: body))?.command.data.groups ?? []
        guard let primary = groups.firstIndex(where: { $0.buckets.contains { $0.id?.lowercased().hasPrefix("gemini-") == true } })
                  ?? groups.firstIndex(where: { $0.name?.lowercased().contains("gemini") == true }),
              let weekly = groups[primary].window(.weekly)
        else {
            // An error body, whatever its status word, says why; anything else is a format change.
            let status = try? decoder.decode(Status.self, from: body)
            let failed = status?.error?.isEmpty == false || status?.status.map { $0.uppercased() != "SUCCESS" } == true
            return .failure(failed ? classifyFailure(stdout: data, stderr: stderr) : .schemaDrift)
        }
        let session = groups.remove(at: primary).window(.session)
        let others = groups.compactMap { group in group.name.flatMap { group.window(.modelWeekly, label: dropping(" models", from: $0)) } }
            .filter { $0.resetsAt != nil || $0.used > 0 }
        return .success(LimitReading(provider: .gemini, fetchedAt: fetchedAt, source: .cliUsage, windows: [weekly] + [session].compactMap(\.self) + others))
    }

    /// What each fault's messages say, the first match standing.
    private static let signs: [(fault: Fault, words: [String])] = [
        (.failed(reason: "Google needs to verify your account. Run `agy` and follow its link."), ["eligib", "verify your account"]),
        // Not the exit status: agy is a Go program, and Go exits 2 for usage errors and panics too.
        (.apiKeyLogin, ["api key", "api_key", "ai studio"]),
        // Network before sign-in, so "couldn't authenticate: dial tcp …" reads as offline.
        (.offline, ["dial tcp", "no such host", "network is unreachable", "connection refused", "connection reset", "i/o timeout",
                    "tls handshake timeout", "context deadline exceeded", "offline", "timed out"]),
        (.signedOut, ["not signed in", "sign in", "signed out", "log in", "login", "not logged", "unauthenticated", "authenticat"]),
    ]

    public static func classifyFailure(stdout: Data, stderr: Data) -> Fault {
        let message = [stdout, stderr].map { data in
            let error = (try? JSONDecoder().decode(Status.self, from: jsonBody(data)))?.error ?? ""
            return String(decoding: data, as: UTF8.self) + "\n" + error
        }.joined(separator: "\n").lowercased()
        return signs.first { $0.words.contains(where: message.contains) }?.fault ?? unreadable
    }

    /// The JSON object in agy's output, without a banner or warning printed around it.
    static func jsonBody(_ data: Data) -> Data {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")), let end = data.lastIndex(of: UInt8(ascii: "}")), start < end
        else { return data }
        return Data(data[start...end])
    }
}
