import Foundation
import HeadroomKit
import notify

/// The exit codes every command returns.
extension Int32 {
    static let ok: Int32 = 0, failure: Int32 = 1, timeout: Int32 = 2, noData: Int32 = 3, usage: Int32 = 64
}

/// The `headroom` command. Reads the files Headroom.app writes: it never touches credentials or the network.
public enum HeadroomCLI {
    public static let version = "0.1.1-beta.5"

    /// `home` holds `snapshot.json`, `tasks.json` and `tasks/`; it defaults to the snapshot's directory.
    public static func run(_ args: [String], environment: [String: String] = ProcessInfo.processInfo.environment,
                           output: @escaping (String) -> Void = { FileHandle.standardOutput.write(Data(($0 + "\n").utf8)) },
                           snapshotURL: URL? = nil, home: URL? = nil, input: CLIInput = .standard,
                           now: @escaping () -> Date = Date.init) -> Int32 {
        let colors = environment["NO_COLOR"]?.nonEmpty == nil && (args.contains("--color") || isatty(STDOUT_FILENO) == 1)
        let args = args.filter { $0 != "--color" }, rest = Array(args.dropFirst())
        let ctx = TaskContext(home: home ?? snapshotURL?.deletingLastPathComponent() ?? SnapshotFile.directory(environment: environment),
                              environment: environment, now: now, output: output, style: Style(colors: colors), input: input, snapshotURL: snapshotURL)

        // `task` and `hooks` take free text (`--note`, `--title`) and print their own help.
        let freeText = ["task", "hooks"].contains(args.first)
        if args.first == "help" || !freeText && (args.contains("--help") || args.contains("-h")) {
            output(usage)
            return .ok
        }
        if args.first == "--version" || !freeText && args.contains("--version") {
            output("headroom \(version)")
            return .ok
        }
        switch args.first {
        case "statusline": return StatusLine.run(rest, ctx: ctx)
        case "wait": return WaitCommand.run(rest, ctx: ctx)
        case "tasks": return TasksCommand.run(rest, ctx: ctx)
        case "task": return TaskCommand.run(rest, ctx: ctx)
        case "hooks": return HooksCommand.run(rest, ctx: ctx)
        case "mcp": return MCPServer(ctx: ctx, snapshotURL: ctx.snapshotFile).serve()
        case nil, "--json", "--refresh":
            let json = args.contains("--json")
            if args.contains("--refresh") { refresh(ctx) }
            guard let snapshot = ctx.snapshot else {
                output(json ? #"{"error":"no_snapshot","message":"Headroom has not written a snapshot yet. Is the app running?"}"#
                       : "No Headroom data yet. Open Headroom.app (it writes \(ctx.snapshotFile.path)).")
                return .noData
            }
            output(json ? jsonOutput(snapshot, now: now()) : Summary(style: ctx.style, now: now()).render(snapshot))
            return .ok
        default:
            output(usage)
            return .usage
        }
    }

    static let usage = """
    usage: headroom [--json] [--refresh]
           headroom statusline [--format claude|tmux|sketchybar|plain] [--provider claude|codex|gemini] [--run ID]
           headroom wait [--provider claude|codex|gemini|any] [--timeout 6h] [--json]
           headroom wait --run ID [--until done|attention] [--timeout 6h] [--json]
           headroom tasks [--run ID] [--all] [--json] [--watch]
           headroom task plan [--run ID] [--title T] [--file PATH | -]
           headroom task add ID --title T [--effort xs|s|m|l|xl|N] [--importance critical|normal|optional] [--steps N]
           headroom task start|done|fail|skip|cancel ID [ID …] | progress|wait ID … (see headroom task --help)
           headroom task status [--titles] | guide | adopt RUN | hook
           headroom hooks install|uninstall|status [--codex] [--enforce] [--instructions] [--settings PATH] [--project]
           headroom mcp

    Shows how much of your weekly Claude, Codex and Gemini allowance is left against the time
    left until renewal, and what long agent runs are doing. Reads the files Headroom.app
    writes; never uses credentials or the network. See headroom(1).
    """

    /// The snapshot plus liveness fields, pretty-printed.
    static func jsonOutput(_ s: Snapshot, now: Date) -> String {
        guard let data = try? SnapshotFile.encoder().encode(s), var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "{}" }
        object["stale"] = !SnapshotFile.writerIsAlive(s)
        object["age_seconds"] = Int(now.timeIntervalSince(s.generatedAt))
        return jsonText(object, pretty: true) ?? "{}"
    }

    /// Asks the app for fresh limits, unless it read them in the last 30 seconds, and gives it up to 10 to write them.
    static func refresh(_ ctx: TaskContext) {
        let before = ctx.snapshot, alive = before.map(SnapshotFile.writerIsAlive) ?? false
        if let before, alive, ctx.now().timeIntervalSince(before.generatedAt) < 30 { return }
        notify_post(SnapshotFile.refreshNotification)
        if alive { ctx.waitForSnapshot(after: before?.generatedAt, timeout: 10) }
    }
}
