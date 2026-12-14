import Foundation
import HeadroomCore
import HeadroomKit

/// Full log scans run in a short-lived child process (`HeadroomApp --scan-logs in out`). Parsing
/// gigabytes of JSONL leaves a fragmented heap and a ~600 MB peak; doing it in a child keeps the
/// resident app near its idle budget. The child reads only local logs and writes only `out`.
enum ScanChild {
    /// Child side. Returns the exit status.
    static func run(input: String, output: String) -> Int32 {
        runBlocking(priority: .utility) {
            let ingestor = LogIngestor(pricer: AppModel.pricer(.standard()), state: PlistStore<IngestState>(url: URL(fileURLWithPath: input)).load())
            _ = await ingestor.scanAll()
            do { try PlistStore<IngestState>(url: URL(fileURLWithPath: output)).save(await ingestor.exportState()) } catch { return 1 }
            return 0
        }
    }

    /// Parent side: the child scans from `stateURL` and writes the result back to it atomically.
    /// Returns the scanned state (decoded once, here).
    static func scan(stateURL: URL) async -> IngestState? {
        guard let exe = Bundle.main.executableURL else { return nil }
        let dir = stateURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let output = dir.appendingPathComponent(".scan-out.plist")
        try? FileManager.default.removeItem(at: output)
        let process = Process()
        process.executableURL = exe
        process.arguments = ["--scan-logs", stateURL.path, output.path]
        process.qualityOfService = .utility
        let ok: Bool = await withCheckedContinuation { cont in
            process.terminationHandler = { p in cont.resume(returning: p.terminationStatus == 0) }
            do { try process.run() } catch { cont.resume(returning: false) }
        }
        guard ok, let state = PlistStore<IngestState>(url: output).load() else {
            try? FileManager.default.removeItem(at: output)
            return nil
        }
        _ = rename(output.path, stateURL.path)
        return state
    }
}

/// Runs a command line switch's work to its exit status, off the main thread.
func runBlocking(priority: TaskPriority? = nil, _ work: @escaping @Sendable () async -> Int32) -> Int32 {
    let done = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var status: Int32 = 1
    Task.detached(priority: priority) {
        status = await work()
        done.signal()
    }
    done.wait()
    return status
}

/// Returns freed malloc pages (including malloc's cache of freed large blocks) to the system
/// after large transient work: now, and again once autoreleased buffers have gone.
enum Memory {
    nonisolated(unsafe) private static var pending = false

    static func relieve() {
        malloc_zone_pressure_relief(nil, 0)
        DispatchQueue.main.async {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                pending = false
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }
}
