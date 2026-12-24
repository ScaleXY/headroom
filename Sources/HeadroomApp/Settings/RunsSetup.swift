import Foundation
import HeadroomKit

/// Where in-app setup reads and writes: the person's home (where `.claude` and `.codex` live),
/// Headroom's own folder (the hook heartbeat) and the environment (`CLAUDE_CONFIG_DIR`, `CODEX_HOME`).
struct AgentSetupContext: Sendable {
    var userHome: URL
    var store: URL
    var environment: [String: String]

    static var current: AgentSetupContext {
        AgentSetupContext(userHome: FileManager.default.homeDirectoryForCurrentUser, store: SnapshotFile.directory,
                          environment: ProcessInfo.processInfo.environment)
    }
}

/// What Settings › Runs › Connect your agents knows about this Mac: each harness, its hooks and
/// instructions, and the `headroom` binary hooks would run.
struct AgentSetupState: Equatable, Sendable {
    struct Harness: Equatable, Sendable {
        var harness: AgentHarness
        /// The harness's folder exists: it's set up on this Mac.
        var present: Bool
        var hooks: HookInstallStatus
        var instructions: AgentInstructions.Status
    }

    var harnesses: [Harness]
    /// The `headroom` hooks run: one on the PATH that survives app updates, else the one inside
    /// Headroom.app; nil when there's neither.
    var binary: String?

    @MainActor static func read(_ c: AgentSetupContext = .current, bundledCLI: String? = CLIInstaller.bundledCLI?.path) -> AgentSetupState {
        let harnesses = AgentHarness.allCases.map { h in
            let settings = HookInstaller.settingsURL(h, userHome: c.userHome, environment: c.environment)
            return Harness(harness: h, present: FileManager.default.fileExists(atPath: settings.deletingLastPathComponent().path),
                           hooks: HookInstaller.status(h, userHome: c.userHome, store: c.store, environment: c.environment),
                           instructions: AgentInstructions.status(h, userHome: c.userHome, environment: c.environment))
        }
        return AgentSetupState(harnesses: harnesses, binary: HookInstaller.defaultBinary(userHome: c.userHome) ?? bundledCLI)
    }

    var present: [Harness] { harnesses.filter(\.present) }
    /// Harnesses with any Headroom hook in place.
    var hooked: [Harness] { present.filter { $0.hooks.installedEvents > 0 } }
    var enforcing: Bool { !hooked.isEmpty && hooked.allSatisfy(\.hooks.enforcing) }
}

/// One row of "Connect your agents": what it is, what it will change, and its control.
struct ConnectRow: Equatable {
    enum Kind: Hashable { case hooks(AgentHarness), instructions, enforce }
    enum Health: Equatable { case good, partial, off, unavailable }

    var kind: Kind
    var title: String
    var detail: String
    var health: Health
    /// The button; nil for the switch row.
    var button: String?
    /// The switch, for the switch row.
    var on = false
    var enabled = true

    /// "~/.claude/settings.json" for paths under the home folder.
    static func tilde(_ path: String, home: URL) -> String {
        let h = home.path.hasSuffix("/") ? String(home.path.dropLast()) : home.path
        return path.hasPrefix(h + "/") ? "~" + path.dropFirst(h.count) : path
    }

    static func rows(_ s: AgentSetupState, home: URL, now: Date) -> [ConnectRow] {
        let hooked = !s.hooked.isEmpty
        return s.harnesses.map { hooksRow($0, binary: s.binary, home: home, now: now) } + [
            instructionsRow(s),
            ConnectRow(kind: .enforce, title: "Send back unfinished tasks",
                       detail: hooked ? "Once per stop, while a task is still marked running." : "Needs the alerts above.",
                       health: s.enforcing ? .good : .off, on: s.enforcing, enabled: hooked && s.binary != nil),
        ]
    }

    private static func hooksRow(_ h: AgentSetupState.Harness, binary: String?, home: URL, now: Date) -> ConnectRow {
        let name = h.harness.displayName, st = h.hooks, path = tilde(st.path, home: home)
        func row(_ detail: String, _ health: Health = .off, button: String = "Install", enabled: Bool = true) -> ConnectRow {
            ConnectRow(kind: .hooks(h.harness), title: "\(name) alerts", detail: detail, health: health, button: button, enabled: enabled)
        }
        if !h.present { return row("\(name) isn't set up on this Mac.", .unavailable, enabled: false) }
        if st.unreadable { return row("\(path) isn't JSON Headroom can safely edit.", .partial, enabled: false) }
        if st.installed {
            let ago = st.lastEventAt.map { TimeFormat.freshness(since: $0, now: now) }
            let heard = ago.map { $0 == "now" ? "last event just now" : "last event \($0) ago" } ?? "no events yet"
            return row("Hooks in \(path) · \(heard)", ago == nil ? .partial : .good, button: "Remove")
        }
        if binary == nil { return row("Needs the headroom command (Advanced).", enabled: false) }
        if st.installedEvents > 0 { return row("\(st.installedEvents) of \(st.totalEvents) hooks in \(path)", .partial, button: "Repair") }
        return row("Adds hooks to \(path), backup in \((st.path as NSString).lastPathComponent).headroom-backup")
    }

    private static func instructionsRow(_ s: AgentSetupState) -> ConnectRow {
        func row(_ detail: String, _ health: Health = .off, button: String = "Add", enabled: Bool = true) -> ConnectRow {
            ConnectRow(kind: .instructions, title: "Have agents report progress", detail: detail, health: health, button: button, enabled: enabled)
        }
        if s.present.isEmpty { return row("Needs Claude Code or Codex on this Mac.", .unavailable, enabled: false) }
        // File names only: the harness folders are the ones the alerts rows name.
        func files(added: Bool) -> String {
            s.present.filter { $0.instructions.present == added }.map { ($0.instructions.path as NSString).lastPathComponent }.joined(separator: " and ")
        }
        let have = files(added: true), missing = files(added: false)
        let lines = AgentInstructions.snippet.split(separator: "\n").count
        if missing.isEmpty { return row("In \(have): agents report as they go.", .good, button: "Remove") }
        if have.isEmpty { return row("Adds \(lines) lines to \(missing), asking agents to report.") }
        return row("In \(have); adds \(lines) lines to \(missing).", .partial)
    }
}

/// What the Connect rows do, on the main actor (small file edits in the person's agent settings).
@MainActor
enum AgentSetupActions {
    /// Runs `kind`'s action against `state`. Returns the sentences the installers wrote, or the error.
    static func perform(_ kind: ConnectRow.Kind, state s: AgentSetupState, context c: AgentSetupContext) -> (message: String, failed: Bool) {
        var done: [String] = [], failed = false
        func install(_ h: AgentHarness, enforce: Bool) throws(HookInstaller.Failure) -> String {
            guard let binary = s.binary else { throw HookInstaller.Failure("Install the headroom command first (Advanced › Command line).") }
            return try HookInstaller.install(h, enforce: enforce, binary: binary, userHome: c.userHome, environment: c.environment)
        }
        do throws(HookInstaller.Failure) {
            switch kind {
            case .hooks(let h):
                guard let harness = s.harnesses.first(where: { $0.harness == h }) else { break }
                // A new harness follows the others' choice on sending tasks back.
                done.append(harness.hooks.installed ? try HookInstaller.uninstall(h, userHome: c.userHome, environment: c.environment)
                    : try install(h, enforce: s.enforcing))
            case .instructions:
                let missing = s.present.filter { !$0.instructions.present }
                for h in missing { done.append(try AgentInstructions.add(h.harness, userHome: c.userHome, environment: c.environment)) }
                for h in s.present where missing.isEmpty {
                    done.append(try AgentInstructions.remove(h.harness, userHome: c.userHome, environment: c.environment))
                }
            case .enforce:
                for h in s.hooked { done.append(try install(h.harness, enforce: !s.enforcing)) }
            }
        } catch {
            done.append(error.message)
            failed = true
        }
        return (done.filter { !$0.isEmpty }.joined(separator: " "), failed)
    }
}
