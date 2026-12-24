import Foundation
import Testing
@testable import HeadroomKit

/// The setup the app's Settings and `headroom hooks` share: always against temporary folders.
@Suite struct AgentSetupTests {
    /// A home folder, and the setup run in it.
    final class Home: @unchecked Sendable {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-setup-\(UUID().uuidString)", isDirectory: true)
        init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: url) }

        subscript(_ path: String) -> String? { try? String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }
        func write(_ path: String, _ text: String) throws { try Data(text.utf8).write(to: place(path)) }
        /// Makes `path` a link to `target`, which is relative to it.
        func link(_ path: String, to target: String) throws { try FileManager.default.createSymbolicLink(atPath: place(path).path, withDestinationPath: target) }
        func attribute(_ path: String, _ key: FileAttributeKey) throws -> NSObject? {
            try FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(path).path)[key] as? NSObject
        }
        private func place(_ path: String) throws -> URL {
            let u = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            return u
        }

        @discardableResult
        func install(enforce: Bool = false, binary: String = "headroom") throws -> String {
            try HookInstaller.install(.claudeCode, enforce: enforce, binary: binary, userHome: url, environment: [:])
        }
        func uninstall(_ harness: AgentHarness = .claudeCode) throws -> String { try HookInstaller.uninstall(harness, userHome: url, environment: [:]) }
        var status: HookInstallStatus { HookInstaller.status(.claudeCode, userHome: url, store: store, environment: [:]) }
        var store: URL { url.appendingPathComponent("store") }

        @discardableResult
        func addInstructions(_ harness: AgentHarness = .claudeCode) throws -> String { try AgentInstructions.add(harness, userHome: url, environment: [:]) }
        @discardableResult
        func removeInstructions(_ harness: AgentHarness = .claudeCode) throws -> String { try AgentInstructions.remove(harness, userHome: url, environment: [:]) }
    }

    static let settings = ".claude/settings.json", memory = ".claude/CLAUDE.md"

    @Test func settingsURLHonoursTheHarnessVariables() {
        let home = URL(fileURLWithPath: "/Users/me")
        let cases: [(AgentHarness, [String: String], String)] = [
            (.claudeCode, [:], "/Users/me/.claude/settings.json"), (.codex, [:], "/Users/me/.codex/hooks.json"),
            (.claudeCode, ["CLAUDE_CONFIG_DIR": "/cfg/claude"], "/cfg/claude/settings.json"), (.claudeCode, ["CLAUDE_CONFIG_DIR": "~/alt"], "/Users/me/alt/settings.json"),
            (.codex, ["CODEX_HOME": "/cfg/codex"], "/cfg/codex/hooks.json"),
        ]
        for (harness, environment, path) in cases {
            #expect(HookInstaller.settingsURL(harness, userHome: home, environment: environment).path == path)
        }
        #expect(HookInstaller.settingsURL(.codex, userHome: home, environment: ["CODEX_HOME": "/x"], project: URL(fileURLWithPath: "/p")).path == "/p/.codex/hooks.json")
        #expect(AgentInstructions.fileURL(.codex, userHome: home, environment: ["CODEX_HOME": "/cfg/codex"]).path == "/cfg/codex/AGENTS.md")
        #expect(AgentInstructions.status(.claudeCode, userHome: home, environment: ["CLAUDE_CONFIG_DIR": "/nowhere"]).path == "/nowhere/CLAUDE.md")
        PT.each(["~": "/Users/me", "~/alt": "/Users/me/alt", "$HOME/alt": "/Users/me/alt", "$HOME": "/Users/me", "/cfg/claude": "/cfg/claude"]) {
            SetupFiles.expand($0, userHome: home).path
        }
    }

    @Test func installStatusAndUninstall() throws {
        let home = Home(), settings = Self.settings
        let original = """
        {
          "model": "opus",
          "hooks": {
            "Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]
          },
          "env": {"A": 1.50}
        }
        """
        try home.write(settings, original)
        var s = home.status
        #expect(!s.installed && s.installedEvents == 0 && s.totalEvents == 7 && !s.unreadable && s.lastEventAt == nil)
        let said = try home.install(enforce: true, binary: "/bin/headroom")
        #expect(said.hasPrefix("Installed Headroom hooks in") && said.contains("backup: settings.json.headroom-backup"))
        #expect(home[settings + ".headroom-backup"] == original)
        // Key order, number text and two-space indentation survive.
        let written = try #require(home[settings])
        #expect(written.hasPrefix("""
        {
          "model": "opus",
          "hooks": {
            "Stop": [
              {
                "hooks": [
                  {
                    "type": "command",
                    "command": "say done"
        """))
        #expect(written.contains("\"env\": {\n    \"A\": 1.50\n  }"))
        s = home.status
        #expect(s.installed && s.enforcing && s.allowsReports)
        // Again: nothing written.
        let before = try home.attribute(settings, .modificationDate)
        #expect(try home.install(enforce: true, binary: "/bin/headroom").contains("already installed"))
        #expect(try home.attribute(settings, .modificationDate) == before)
        // Heartbeat.
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        HookInstaller.recordHeartbeat(.claudeCode, at: t, store: home.store)
        #expect(home.status.lastEventAt == t)
        #expect(HookInstaller.lastEvent(.codex, store: home.store) == nil)
        // Uninstall restores the user's content exactly (formatting aside).
        #expect(try home.uninstall().hasPrefix("Removed"))
        #expect(try OrderedJSON.parse(Data(#require(home[settings]).utf8)) == OrderedJSON.parse(Data(original.utf8)))
        #expect(try home.uninstall().hasPrefix("No Headroom hooks"))
        #expect(try home.uninstall(.codex).hasPrefix("No Headroom hooks"))
        // The backup is still the file from before Headroom.
        #expect(home[settings + ".headroom-backup"] == original)
    }

    @Test func refusesWhatItCannotEditSafely() throws {
        let home = Home()
        for bad in ["[]", #"{"hooks": "x"}"#, #"{"hooks": {"Stop": {"command": "x"}}}"#, "{ nope"] {
            try home.write(Self.settings, bad)
            #expect(throws: HookInstaller.Failure.self, "\(bad)") { try home.install() }
            #expect(home[Self.settings] == bad)
        }
        #expect(home.status.unreadable)
        // An odd permissions value is left alone; the hooks still go in.
        try home.write(Self.settings, #"{"permissions": ["x"]}"#)
        try home.install()
        let root = try OrderedJSON.parse(Data(try #require(home[Self.settings]).utf8))
        #expect(root["permissions"] == .array([.string("x")]) && root["hooks"]?["SessionStart"] != nil)
    }

    @Test func writesThroughASymlink() throws {
        let home = Home(), link = FileAttributeType.typeSymbolicLink.rawValue as NSString
        try home.write("dotfiles/settings.json", "{}")
        try home.link(Self.settings, to: home.url.appendingPathComponent("dotfiles/settings.json").path)
        try home.install()
        #expect(try home.attribute(Self.settings, .type) == link)
        #expect(home["dotfiles/settings.json"]?.contains("headroom task hook") == true)
        // The same for the instructions file, by a relative link.
        try home.write("dotfiles/CLAUDE.md", "# Mine\n")
        try home.link(Self.memory, to: "../dotfiles/CLAUDE.md")
        try home.addInstructions()
        #expect(home["dotfiles/CLAUDE.md"]?.hasPrefix("# Mine\n\n<!-- headroom:begin -->") == true)
        #expect(try home.attribute(Self.memory, .type) == link)
    }

    @Test func instructionsAreIdempotent() throws {
        let home = Home(), snippet = AgentInstructions.snippet, lines = snippet.split(separator: "\n"), agents = ".codex/AGENTS.md"
        #expect(lines.first == "<!-- headroom:begin -->" && lines.last == "<!-- headroom:end -->" && lines.count - 2 <= 6)
        #expect(snippet.contains("headroom task guide"))
        // Created when missing.
        #expect(!AgentInstructions.status(.codex, userHome: home.url, environment: [:]).present)
        #expect(try home.addInstructions(.codex).hasPrefix("Added"))
        #expect(home[agents] == snippet + "\n")
        #expect(try home.addInstructions(.codex).contains("already"))
        #expect(AgentInstructions.status(.codex, userHome: home.url, environment: [:]).present)
        #expect(try home.removeInstructions(.codex).hasPrefix("Removed"))
        #expect(home[agents] == "")
        #expect(try home.removeInstructions(.codex).hasPrefix("No Headroom"))
    }

    /// Around the person's own text, which is left exactly; an older block is updated in place. A
    /// begin marker left behind with no end (a block cut short by hand) must not make an update or
    /// removal take everything from there to the real block's end with it.
    @Test(arguments: ["# Rules\n\nBe brief.\n", AgentInstructions.begin + "\n\n# My rules\n\nKeep these.\n"])
    func instructionsLeaveYourOwnTextAlone(mine: String) throws {
        let home = Home(), memory = Self.memory, old = "\n<!-- headroom:begin -->\nold words\n<!-- headroom:end -->\n"
        try home.write(memory, mine)
        try home.addInstructions()
        #expect(home[memory] == mine + "\n" + AgentInstructions.snippet + "\n")
        try home.removeInstructions()
        #expect(home[memory] == mine)
        for after in ["", "\n## More\n"] {
            try home.write(memory, mine + old + after)
            try home.addInstructions()
            #expect(home[memory] == mine + "\n" + AgentInstructions.snippet + "\n" + after)
            try home.removeInstructions()
            #expect(home[memory] == mine + after)
        }
    }

    @Test func orderedJSONRoundTrips() throws {
        let text = #"{"z": [1, -2.5e3, true, null, "a\"b\\cé😀\n"], "a": {}, "m": []}"#
        let v = try OrderedJSON.parse(Data(text.utf8))
        #expect(v.members?.map(\.key) == ["z", "a", "m"])
        #expect(v["z"]?.elements?[4] == .string("a\"b\\cé😀\n"))
        #expect(v.serialized() == "{\n  \"z\": [\n    1,\n    -2.5e3,\n    true,\n    null,\n    \"a\\\"b\\\\cé😀\\n\"\n  ],\n  \"a\": {},\n  \"m\": []\n}")
        #expect(try OrderedJSON.parse(Data(v.serialized().utf8)) == v)
        for bad in ["", "{", "[1,]", "{\"a\" 1}", "tru", "01x", "\"\u{01}\""] {
            #expect(throws: OrderedJSON.ParseError.self, "\(bad)") { try OrderedJSON.parse(Data(bad.utf8)) }
        }
        var o = OrderedJSON.object([.init("a", .number("1"))])
        o["b"] = .bool(true)
        o["a"] = .null
        #expect(o.members?.map(\.key) == ["a", "b"] && o["a"] == .null)
        o["a"] = nil
        #expect(o.members?.map(\.key) == ["b"])
    }

    /// A binary under a folder with an apostrophe is written as `'…'\''…'`: reinstalling must
    /// still find it (it used to add another copy each time, and uninstall left them all).
    @Test func aBinaryPathWithAnApostropheIsStillOurs() throws {
        let binary = "/Volumes/Bob's Disk/bin/headroom", command = #"'/Volumes/Bob'\''s Disk/bin/headroom' task hook --enforce"#
        #expect(HookInstaller.hookCommand(binary: binary, enforce: true, harness: .claudeCode) == command)
        PT.each([command: true, #"'/Volumes/Bob'\''s Disk/bin/other' task hook"#: false, #"'/a/headroom'\''x' task hook"#: false], HookInstaller.isOurs)
        let home = Home(), settings = Self.settings
        try home.write(settings, #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}]}}"#)
        try home.install(enforce: true, binary: binary)
        let once = home[settings]
        #expect(try home.install(enforce: true, binary: binary).contains("already installed"))
        #expect(home[settings] == once)
        #expect(home.status.installed)
        _ = try home.uninstall()
        #expect(home[settings]?.contains("headroom") == false && home[settings]?.contains("say done") == true)
    }
}
