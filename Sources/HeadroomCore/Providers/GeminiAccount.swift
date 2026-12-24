import Foundation

/// Consumer account claims from Antigravity's local ID token.
struct GeminiAccount: Decodable, Sendable {
    let email: String?
    let sub: String?

    var key: String? { (sub ?? email).map { AccountKey.make(prefix: "gemini", parts: [$0]) } }

    static func read(home: URL) -> Self? {
        guard let data = try? Data(contentsOf: home.appendingPathComponent(".gemini/jetski-standalone-oauth-token")),
              let token = jsonObject(data)?["id_token"] as? String else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts.contains("") else { return nil }
        let base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let claims = Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4))
        return claims.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
}
