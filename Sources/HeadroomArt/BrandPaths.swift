import CoreGraphics
import Foundation

/// The real Claude, OpenAI and Gemini marks, read from `assets/brand/*.svg` (copied into the app's and
/// the widget extension's Resources by `make app`). 24×24 viewBox.
public enum BrandPaths {
    nonisolated(unsafe) private static var cache: [String: CGPath] = [:]
    private static let lock = NSLock()

    /// `claude`, `openai` or `gemini`; an empty path when the file can't be found.
    public static func path(named name: String) -> CGPath {
        lock.withLock {
            if let path = cache[name] { return path }
            // Development runs (`swift run`) read straight from the repository.
            let repo = URL(fileURLWithPath: #filePath).appending(path: "../../../assets/brand/\(name).svg").standardizedFileURL
            let files = [Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "brand"), repo]
            let data = files.lazy.compactMap { $0.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.firstMatch(of: #/\sd="([^"]+)"/#)?.1 }.first
            let path = data.map { SVGPath.parse(String($0)) } ?? CGMutablePath()
            cache[name] = path
            return path
        }
    }
}
