import Foundation
import HeadroomCore

/// Installs `headroom` into `~/.local/bin` (symlink into the app) and its man page.
@MainActor
enum CLIInstaller {
    private static let local = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local")
    private static let command = local.appendingPathComponent("bin/headroom")

    static var bundledCLI: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/headroom")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// `status` says how it went.
    static func install() {
        guard let cli = bundledCLI, (try? link(command, to: cli)) != nil,
            let man = Bundle.main.url(forResource: "headroom", withExtension: "1") else { return }
        try? link(local.appendingPathComponent("share/man/man1/headroom.1"), to: man)
    }

    /// Puts a symlink at `url`, in place of whatever is there.
    private static func link(_ url: URL, to target: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? fm.attributesOfItem(atPath: url.path)) != nil { try fm.removeItem(at: url) }
        try fm.createSymbolicLink(at: url, withDestinationURL: target)
    }

    /// Whether the command is in place, and whether its folder is on the PATH (read from the login shell, like the CLI resolver).
    static func status() async -> (installed: Bool, onPath: Bool) {
        let installed = (try? FileManager.default.destinationOfSymbolicLink(atPath: command.path)) != nil
        let shell = try? await SystemProcessRunner().run("/bin/zsh", arguments: ["-lc", "printf %s \"$PATH\""], currentDirectory: nil, timeout: 5)
        guard let shell, shell.status == 0 else { return (installed, true) }
        let folders = String(decoding: shell.stdout, as: UTF8.self).split(separator: ":")
        return (installed, folders.contains { ($0 as NSString).expandingTildeInPath == command.deletingLastPathComponent().path })
    }
}
