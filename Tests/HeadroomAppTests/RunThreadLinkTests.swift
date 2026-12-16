import Foundation
import Testing
@testable import HeadroomApp
import HeadroomKit

@Suite struct RunThreadLinkTests {
    @Test func linksOpenOnlyWithTheirOwnApp() {
        let t3 = RunThreadLink.t3Code, claude = RunThreadLink.claudeDesktop, link = "t3code://threads/env/thread"
        let installed: Set<String> = [t3, claude, "com.googlecode.iterm2"]
        func target(_ host: String?, _ link: String?, running: [String] = [], installed: Set<String> = installed) -> RunThreadLink.Target? {
            RunThreadLink.target(link: link, host: host, running: running, installed: installed.contains).map { .init(link: $0.link, app: $0.app) }
        }
        // Running or not, T3 Code opens on the thread; so does the Claude desktop app.
        #expect(target(t3, link, running: [t3]) == .init(link: link, app: t3))
        #expect(target(t3, link) == .init(link: link, app: t3))
        #expect(target(claude, "claude://code/continue?session=local_1") == .init(link: "claude://code/continue?session=local_1", app: claude))
        // Another app's scheme, a web link, a host with no threads, no link, or the app gone: nothing.
        #expect(target(t3, "https://example.com/x", running: [t3]) == nil)
        #expect(target(t3, "claude://code/continue?session=local_1", running: [t3]) == nil)
        #expect(target("iTerm.app", link, running: ["com.googlecode.iterm2"]) == nil)
        #expect(target(t3, nil, running: [t3]) == nil)
        #expect(target(t3, link, installed: []) == nil)
    }

    @Test func claudeDesktopSessionsAreFoundByTheirCLIId() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-ccd-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("account/org", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ id: String, cli: String, archived: Bool = false) throws {
            let json: [String: Any] = ["sessionId": id, "cliSessionId": cli, "isArchived": archived]
            try JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent("\(id).json"))
        }
        let named = "98fdedf8-dfe4-4e4f-99d9-00f2bc8a6f7f", renamed = "1e89dae6-86ec-4860-82ea-f23e3efe578f"
        let archived = "554ff703-2639-4ab4-b177-6ea3502e504f", other = "0c5e2c51-0d7e-4b8f-9d6a-2f7b8e1c9a11"
        try write("local_\(named)", cli: named)
        try write("local_\(other)", cli: renamed)
        try write("local_\(archived)", cli: archived, archived: true)
        #expect(RunThreadLink.claudeDesktopLink(session: named, root: root) == "claude://code/continue?session=local_\(named)")
        #expect(RunThreadLink.claudeDesktopLink(session: renamed, root: root) == "claude://code/continue?session=local_\(other)")
        #expect(RunThreadLink.claudeDesktopLink(session: archived, root: root) == nil)
        #expect(RunThreadLink.claudeDesktopLink(session: "2f6c1a3e-8d1b-4c55-9a43-0e6f4b9d7a21", root: root) == nil)
        #expect(RunThreadLink.claudeDesktopLink(session: "not-a-session", root: root) == nil)
    }
}

extension RunThreadLink {
    /// For comparing in tests.
    struct Target: Equatable { var link: String, app: String }
}
