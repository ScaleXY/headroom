import Foundation
import HeadroomCore

/// Installs `headroom` into `~/.local/bin` (symlink into the app) and its man page.
@MainActor
enum CLIInstaller {
    static var binDir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin") }
    static var manDir: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/man/man1") }

    static var bundledCLI: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/headroom")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    static func install() -> String {
        guard let cli = bundledCLI else { return "This build has no bundled CLI (run from Headroom.app)." }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
            let link = binDir.appendingPathComponent("headroom")
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil || fm.fileExists(atPath: link.path) { try fm.removeItem(at: link) }
            try fm.createSymbolicLink(at: link, withDestinationURL: cli)
            if let man = Bundle.main.url(forResource: "headroom", withExtension: "1") {
                try fm.createDirectory(at: manDir, withIntermediateDirectories: true)
                let dest = manDir.appendingPathComponent("headroom.1")
                if fm.fileExists(atPath: dest.path) || (try? fm.destinationOfSymbolicLink(atPath: dest.path)) != nil { try fm.removeItem(at: dest) }
                try fm.createSymbolicLink(at: dest, withDestinationURL: man)
            }
            return "Installed ~/.local/bin/headroom and headroom(1)."
        } catch {
            return "Couldn't install: \(error.localizedDescription)"
        }
    }

    /// Install state plus a PATH hint (read from the login shell, like the CLI resolver).
    static func status() async -> String {
        let link = binDir.appendingPathComponent("headroom")
        let installed = (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil
        let path = await loginShellPATH()
        let onPath = path.map { $0.split(separator: ":").contains { ($0 as NSString).expandingTildeInPath == binDir.path } } ?? true
        var parts: [String] = [installed ? "Installed at ~/.local/bin/headroom." : "Not installed."]
        if !onPath { parts.append("~/.local/bin isn't on your PATH. Add it in ~/.zshrc: export PATH=\"$HOME/.local/bin:$PATH\"") }
        return parts.joined(separator: " ")
    }

    private static func loginShellPATH() async -> String? {
        let result = try? await SystemProcessRunner().run("/bin/zsh", arguments: ["-lc", "printf %s \"$PATH\""], currentDirectory: nil, timeout: 5)
        guard let r = result, r.status == 0 else { return nil }
        return String(decoding: r.stdout, as: UTF8.self)
    }
}
