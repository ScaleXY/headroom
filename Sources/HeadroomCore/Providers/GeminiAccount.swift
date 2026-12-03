import Foundation

/// Consumer account claims from Antigravity's local ID token.
struct GeminiAccount: Decodable, Sendable {
    let email: String?
    let sub: String?

    var key: String? { (sub ?? email).map { AccountKey.make(prefix: "gemini", parts: [$0]) } }

    private struct TokenFile: Decodable {
        let idToken: String

        enum CodingKeys: String, CodingKey { case idToken = "id_token" }
    }

    static func read(home: URL) -> Self? {
        let file = home.appendingPathComponent(".gemini/jetski-standalone-oauth-token")
        let decoder = JSONDecoder()
        guard let data = try? Data(contentsOf: file),
              let token = try? decoder.decode(TokenFile.self, from: data)
        else { return nil }
        let parts = token.idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        let base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let payload = Data(base64Encoded: padded), let claims = try? decoder.decode(Self.self, from: payload) else { return nil }
        return claims
    }
}
