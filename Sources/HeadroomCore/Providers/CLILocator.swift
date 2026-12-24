import Foundation
import HeadroomKit

public enum CLITool: String, Sendable {
    case claude, codex, agy
}

/// Finds provider CLI executables (PLAN §5.5): a user override first, then the login shell's
/// `command -v`, then the usual install locations. Remembers each answer for an hour, or until the
/// user changes its override.
public actor CLIResolver {
    private let run: ProcessRunner
    private let home: String
    private let isExecutable: @Sendable (String) -> Bool
    private let now: @Sendable () -> Date
    private var overrides: [CLITool: String] = [:]
    private var cache: [CLITool: (path: String?, at: Date)] = [:]

    public init(
        run: @escaping ProcessRunner = runProcess, home: String = NSHomeDirectory(),
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        (self.run, self.home, self.isExecutable, self.now) = (run, home, isExecutable, now)
    }

    public func setOverride(_ path: String?, for tool: CLITool) {
        overrides[tool] = path
        cache[tool] = nil
    }

    public func path(for tool: CLITool) async -> String? {
        if let hit = cache[tool], now().timeIntervalSince(hit.at) < 3600 { return hit.path }
        let override = overrides[tool]
        let path = await locate(tool)
        // Set while the shell was answering, a new override stands: don't remember this answer over it.
        if overrides[tool] == override { cache[tool] = (path, now()) }
        return path
    }

    private func locate(_ tool: CLITool) async -> String? {
        if let override = overrides[tool]?.trimmingCharacters(in: .whitespaces), !override.isEmpty {
            let expanded = override.hasPrefix("~") ? home + override.dropFirst() : override
            return isExecutable(expanded) ? expanded : nil
        }
        // `tool.rawValue` is a fixed identifier, never user input.
        let shell = try? await run("/bin/zsh", ["-lc", "command -v \(tool.rawValue)"], nil, 5)
        let answer = shell?.status == 0 ? String(decoding: shell!.stdout, as: UTF8.self).split(whereSeparator: \.isNewline).first : nil
        let known = [home + "/.local/bin", home + "/.bun/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin"]
        return ([answer?.trimmingCharacters(in: .whitespaces) ?? ""] + known.map { $0 + "/" + tool.rawValue })
            .first { $0.hasPrefix("/") && isExecutable($0) }
    }
}
