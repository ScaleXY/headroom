import AppKit
import HeadroomKit

/// Opens a run's session on its own thread, in the apps that have links to threads: T3 Code
/// (`run.link`, recorded by the hook) and the Claude desktop app (its own session id, looked up
/// on click). `RunActions.openSession` tries this first and falls back to `RunHost.plan`, which
/// only brings the app forward.
enum RunThreadLink {
    static let t3Code = "com.t3tools.t3code"
    static let claudeDesktop = "com.anthropic.claudefordesktop"

    /// The link schemes each app opens threads with. A run's link only opens with its own host
    /// app, and only in that app's scheme: a journal can't make Headroom open anything else.
    static let schemes: [String: Set<String>] = [
        t3Code: ["t3code", "t3code-dev"],
        claudeDesktop: ["claude"],
    ]

    /// Opens the run's thread and says whether it did.
    @MainActor
    static func open(_ run: TaskRun) -> Bool {
        let ws = NSWorkspace.shared
        let running = ws.runningApplications.compactMap(\.bundleIdentifier)
        // The Claude desktop app's own id for the session is only in its records: read on click.
        let link = run.link ?? (RunHost.candidates(run.host).contains(claudeDesktop) ? claudeDesktopLink(session: run.id) : nil)
        guard let (link, id) = target(link: link, host: run.host, running: running, installed: { ws.urlForApplication(withBundleIdentifier: $0) != nil }),
              let url = URL(string: link) else { return false }
        // The copy that's running, so a second channel of the same app (T3 Code Alpha and
        // Nightly share a bundle id) isn't launched over it.
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first
        guard let appURL = app?.bundleURL ?? ws.urlForApplication(withBundleIdentifier: id) else { return false }
        ws.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            // The app refused the link: at least bring it forward.
            guard error != nil else { return }
            Task { @MainActor in app?.activate() }
        }
        return true
    }

    /// The link and the app to open it with: one of the host's apps, running first, that takes it.
    static func target(link: String?, host: String?, running: [String], installed: (String) -> Bool) -> (link: String, app: String)? {
        guard let link else { return nil }
        let options = RunHost.candidates(host)
        return (options.filter(running.contains) + options.filter(installed)).first { opens(link, with: $0) }.map { (link, $0) }
    }

    /// Whether `link` is a thread link `app` opens: its scheme is the app's own, with a host.
    static func opens(_ link: String, with app: String) -> Bool {
        guard let schemes = schemes[app], let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              schemes.contains(scheme), !(url.host ?? "").isEmpty else { return false }
        return true
    }

    /// The Claude desktop app's link to a Claude Code session it runs, by the CLI session id the
    /// run is keyed by. The app names its sessions `local_<id>`, not always after the CLI's id, so
    /// this reads its session records (`claude-code-sessions/<account>/<org>/local_*.json`).
    /// Archived sessions don't open: nil then, and the app is only brought forward.
    static func claudeDesktopLink(session: String, root: URL = claudeSessionsRoot) -> String? {
        guard UUID(uuidString: session) != nil else { return nil }
        let fm = FileManager.default
        func children(_ url: URL) -> [URL] { (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] }
        let folders = children(root).flatMap(children)
        func link(_ url: URL) -> String?? {
            guard let data = fm.contents(atPath: url.path), data.count < 4 << 20,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = json["sessionId"] as? String,
                  (json["cliSessionId"] as? String)?.lowercased() == session.lowercased() else { return nil }
            guard json["isArchived"] as? Bool != true, id.hasPrefix("local_"), id.count <= 70,
                  id.dropFirst(6).allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }) else { return .some(nil) }
            return "claude://code/continue?session=\(id)"
        }
        // Most sessions are named after the CLI's id; the rest need their records read.
        for folder in folders { if let found = link(folder.appendingPathComponent("local_\(session).json")) { return found } }
        for folder in folders {
            for file in children(folder) where file.lastPathComponent.hasPrefix("local_") && file.pathExtension == "json" {
                if let found = link(file) { return found }
            }
        }
        return nil
    }

    static var claudeSessionsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
    }
}
