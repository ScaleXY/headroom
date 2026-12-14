import Foundation
import HeadroomKit
import Synchronization

/// The complete set of app-server requests Headroom can send (PLAN §5.2, §10). There is no
/// case, and no code path, for redeeming a reset credit, refreshing tokens, logging in or out,
/// or starting a thread or turn.
public enum CodexMethod: String, CaseIterable, Sendable, Hashable {
    case initialize
    case accountRead = "account/read"
    case rateLimitsRead = "account/rateLimits/read"
}

/// The only notification Headroom sends.
public enum CodexNotification: String, CaseIterable, Sendable, Hashable {
    case initialized
}

/// Encodes allowlisted requests. Their params are constants: `account/read` always says
/// `refreshToken: false` (`true` would make the server refresh tokens), and the rate-limits
/// params have no `supportsLunaReserve` field.
public enum CodexRequest {
    public static func encode(_ method: CodexMethod, id: Int) -> Data {
        let params: [String: Any] = switch method {
        case .initialize:
            ["clientInfo": ["name": "headroom", "title": "Headroom", "version": "1.0"], "capabilities": ["experimentalApi": false]]
        case .accountRead: ["refreshToken": false]
        case .rateLimitsRead: ["excludeResetCreditDetails": false]
        }
        return line(["id": id, "method": method.rawValue, "params": params])
    }

    public static func encode(_ notification: CodexNotification) -> Data { line(["method": notification.rawValue]) }

    private static func line(_ message: [String: Any]) -> Data {
        ((try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()) + Data([0x0A])
    }
}

/// How the app-server is reached.
public struct CodexLaunch: Sendable, Hashable {
    public enum Mode: String, Sendable, Hashable {
        /// Proxy to the user's already-running app-server daemon.
        case proxy
        /// A private, isolated server that exits when the read is done.
        case spawn
    }

    public var mode: Mode
    public var executable: String
    public var arguments: [String]
    public var workingDirectory: String?

    /// Overrides that keep a spawned server from booting MCP servers, plugins, marketplace sync,
    /// hooks, a daemon or the updater (PLAN §14.2). The `-c features.X=false` form tolerates
    /// feature names a future Codex drops; `--disable <unknown>` would make the server exit.
    /// `model_provider = "openai"` makes the read describe the ChatGPT login in `auth.json`.
    public static let isolationOverrides: [String] = [
        "features.plugins=false", "features.remote_plugin=false", "features.apps=false", "features.plugin_sharing=false",
        "features.hooks=false", "features.daemon_auto_start=false", "features.in_app_updates=false",
        "mcp_servers={}", "analytics.enabled=false", #"model_provider="openai""#,
    ].flatMap { ["-c", $0] }

    public static func spawn(codex: String, workingDirectory: String?) -> CodexLaunch {
        CodexLaunch(mode: .spawn, executable: codex, arguments: ["app-server"] + isolationOverrides, workingDirectory: workingDirectory)
    }

    public static func proxy(codex: String, workingDirectory: String?) -> CodexLaunch {
        CodexLaunch(mode: .proxy, executable: codex, arguments: ["app-server", "proxy"], workingDirectory: workingDirectory)
    }
}

/// A newline-delimited JSON channel to an app-server.
public protocol JSONLineChannel: Sendable {
    func send(_ line: Data) async throws
    /// The next line, or nil when the server closed its output.
    func nextLine() async throws -> Data?
    /// Ends the server: close stdin, then terminate, then kill. Never leaves it running.
    func close() async
}

public protocol CodexChannelFactory: Sendable {
    func open(_ launch: CodexLaunch) async throws -> any JSONLineChannel
}

/// Says whether the user's app-server daemon is listening.
public protocol CodexDaemonProbe: Sendable {
    func isDaemonListening() -> Bool
}

/// Connects to `~/.codex/app-server-control/app-server-control.sock` and hangs up immediately.
public struct UnixSocketDaemonProbe: CodexDaemonProbe {
    let socketPath: String

    public init(home: String = NSHomeDirectory()) {
        socketPath = home + "/.codex/app-server-control/app-server-control.sock"
    }

    public func isDaemonListening() -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        // The rest of `sun_path` is zeros, so a path shorter than it is terminated.
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return false }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: socketPath.utf8) }
        return withUnsafeBytes(of: &addr) { raw in
            connect(fd, raw.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(raw.count)) == 0
        }
    }
}

/// Spawns the app-server with `Foundation.Process` and speaks newline-delimited JSON over stdio.
public struct ProcessChannelFactory: CodexChannelFactory {
    public init() {}

    public func open(_ launch: CodexLaunch) async throws -> any JSONLineChannel {
        try ProcessLineChannel(launch)
    }
}

final class ProcessLineChannel: JSONLineChannel {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    /// The server's lines, ending when it closes its output or `close()` is called.
    private let lines = AsyncStream.makeStream(of: Data.self)
    private let closed = Atomic(false)

    init(_ launch: CodexLaunch) throws {
        process.executableURL = URL(fileURLWithPath: launch.executable)
        process.arguments = launch.arguments
        if let dir = launch.workingDirectory { process.currentDirectoryURL = URL(fileURLWithPath: dir) }
        process.environment = ProcessInfo.processInfo.environment.merging(["NO_COLOR": "1", "RUST_LOG": "error"]) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A write to a server that has exited must throw (EPIPE), not end Headroom with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let partial = Mutex(Data())
        output.fileHandleForReading.readabilityHandler = { [lines = lines.continuation] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return lines.finish()
            }
            partial.withLock { buffer in
                buffer.append(data)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    if !line.isEmpty { lines.yield(line) }
                }
            }
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw ProcessLaunchError(executable: launch.executable)
        }
    }

    func send(_ line: Data) async throws {
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    func nextLine() async throws -> Data? {
        for await line in lines.stream { return line }
        return nil
    }

    func close() async {
        lines.continuation.finish()
        guard !closed.exchange(true, ordering: .relaxed) else { return }
        try? input.fileHandleForWriting.close()
        await exits(within: 10)
        if process.isRunning { process.terminate() }
        await exits(within: 15)
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        output.fileHandleForReading.readabilityHandler = nil
    }

    private func exits(within tenths: Int) async {
        for _ in 0..<tenths where process.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
    }
}
