import Foundation
import HeadroomCore
import HeadroomKit

// Dev and benchmark tool (PLAN §4.4, §11 lane 1c). Read-only toward ~/.claude and ~/.codex;
// the incremental benchmark writes only into a temporary directory.
//
//   HeadroomBench scan [--cutoff EPOCH] [--parallel N] [--home DIR] [--quiet]
//   HeadroomBench incremental
//   HeadroomBench tasks [--home DIR] [--rounds N]
//   HeadroomBench reads [--count N]
//   HeadroomBench zstd-check [N]

let args = Array(CommandLine.arguments.dropFirst())
let userHome = FileManager.default.homeDirectoryForCurrentUser

func option(_ name: String) -> String? {
    args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
}

func option<T: LosslessStringConvertible>(_ name: String, _ fallback: T) -> T { option(name).flatMap(T.init) ?? fallback }

func home(or fallback: URL) -> URL { option("--home").map { URL(fileURLWithPath: $0) } ?? fallback }

func wallClock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

/// Milliseconds one run of `body` takes, averaged over `rounds`.
func milliseconds(rounds: Int = 1, _ body: () throws -> Void) rethrows -> Double {
    let t0 = wallClock()
    for _ in 0..<rounds { try body() }
    return (wallClock() - t0) * 1000 / Double(rounds)
}

func stderr(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

/// Every file under `root` whose path ends in `suffix`.
func logs(under root: URL, suffix: String) -> [URL] {
    (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL] ?? []).filter { $0.path.hasSuffix(suffix) }
}

func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

let noPrice: EventPricer = { _ in .unpriced }

switch args.first ?? "scan" {
case "reads":
    // Live read-only probe of memory per step: Keychain read, usage API, Codex app-server, status pages.
    func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }
    print(String(format: "start %.1f MB", footprintMB()))
    let resolver = CLIResolver()
    let claude = ClaudeUsageClient(refreshedBy: nil)
    let codex = CodexAppServerClient { await resolver.path(for: .codex) }
    let status = StatusClient.live
    for i in 0..<option("--count", 3) {
        func step(_ what: String) { print(String(format: "[%d] %@ %.1f MB", i, what, footprintMB())) }
        _ = try? await ClaudeCredentialReader.live.read()
        step("keychain")
        step("claude " + (await claude.read().fault == nil ? "ok" : "fault"))
        step("codex " + (await codex.read().fault == nil ? "ok" : "fault"))
        _ = await status.fetch(.claude)
        step("status")
    }

case "scan":
    let cutoff = option("--cutoff", Date().timeIntervalSince1970 - 35 * 86400)
    let parallel = option("--parallel", 4)
    let fixedNow = Date(timeIntervalSince1970: cutoff + 35 * 86400)
    let ingestor = LogIngestor(roots: .standard(home: home(or: userHome)), pricer: noPrice, parallelism: parallel, now: { fixedNow })
    let t0 = wallClock()
    let report = await ingestor.scanAll()
    let elapsed = wallClock() - t0
    // Token classes and events per provider, model and UTC day, and per provider.
    var rows: [String: [Int64]] = [:], grand: [String: [Int64]] = [:]
    for s in await ingestor.buckets().allSlots {
        let day = Date(timeIntervalSince1970: TimeInterval(Int(s.key.slot) * UsageBuckets.slotSeconds)).formatted(.iso8601.year().month().day())
        let t = s.totals.tokens
        let counts = [t.newInput, t.cacheWrite5m, t.cacheWrite1h, t.cacheRead, t.output, Int64(s.totals.events)]
        func add(to sums: inout [String: [Int64]], _ key: String) { sums[key] = zip(sums[key] ?? [0, 0, 0, 0, 0, 0], counts).map(+) }
        add(to: &rows, "\(s.key.provider.rawValue) \(s.model) \(day)")
        add(to: &grand, s.key.provider.rawValue)
    }
    func line(_ counts: [Int64]) -> String { counts.map(String.init).joined(separator: " ") }
    if !args.contains("--quiet") {
        for key in rows.keys.sorted() { print(key, line(rows[key]!)) }
    }
    for p in grand.keys.sorted() { stderr("TOTAL \(p) " + line(grand[p]!)) }
    stderr(String(format: "first-scan %.3fs parallel=%d files visited=%d read=%d processed=%.0f MB events=%d errors=%d",
                  elapsed, parallel, report.filesVisited, report.filesRead, Double(report.bytesProcessed) / 1e6, await ingestor.eventCount,
                  report.errors.count))
    for e in report.errors.prefix(5) { stderr("  error: \(e)") }
    let state = await ingestor.exportState()
    stderr("state.plist size: \(try PropertyListEncoder().encode(state).count / 1024) KB, cursors=\(state.cursors.count)")

case "incremental":
    // Appends real Claude log bytes to a temp copy and times ingest(paths:) per appended MB.
    guard let big = logs(under: userHome.appendingPathComponent(".claude/projects"), suffix: ".jsonl").max(by: { size($0) < size($1) }) else {
        print("no Claude logs")
        exit(1)
    }
    let source = try Data(contentsOf: big)
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-bench-\(getpid())")
    let file = tmp.appendingPathComponent("claude/p/s.jsonl")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    // Split at a newline near the middle.
    let cut = (source[(source.count / 2)...].firstIndex(of: 0x0A) ?? source.count) + 1
    try source.prefix(cut).write(to: file)
    let ingestor = LogIngestor(roots: LogRoots(claude: [tmp.appendingPathComponent("claude")], codex: [tmp.appendingPathComponent("codex")]),
                               pricer: noPrice)
    _ = await ingestor.scanAll()
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: source.suffix(from: min(cut, source.count)))
    try handle.close()
    let t0 = wallClock()
    let r = await ingestor.ingest(paths: [file.path])
    let ms = (wallClock() - t0) * 1000
    let mb = Double(r.bytesProcessed) / 1e6
    print(String(format: "incremental: %.1f MB appended, %.2f ms, %.2f ms/MB, events=%d", mb, ms, ms / max(mb, 0.001), r.eventsAdded))

case "tasks":
    // Reads and folds every run's event files the way the app does on each refresh. Read-only.
    let home = home(or: SnapshotFile.directory)
    let rounds = option("--rounds", 20)
    let runs = TaskJournal.runs(home: home)
    let bytes = runs.reduce(0) { sum, run in
        TaskJournal.Stream.allCases.reduce(sum) {
            $0 + ((try? FileManager.default.attributesOfItem(atPath: TaskJournal.url(run: run, stream: $1, home: home).path)[.size] as? Int) ?? 0)
        }
    }
    var events: [String: [TaskEvent]] = [:]
    let readMs = milliseconds(rounds: rounds) { for run in runs { events[run] = TaskJournal.read(run: run, home: home) } }
    let now = Date()
    let foldMs = milliseconds(rounds: rounds) { for run in runs { _ = TaskFold.fold(events[run] ?? [], now: now) } }
    let count = events.values.reduce(0) { $0 + $1.count }
    print(String(format: "tasks: runs=%d events=%d %.0f KB  read+decode %.2f ms  fold %.2f ms  (%.1f µs/event decode)",
                 runs.count, count, Double(bytes) / 1024, readMs, foldMs, readMs * 1000 / Double(max(count, 1))))
    // `tasks.json` as the app wrote it: what every `headroom tasks` and statusline reads, and what each changed fold writes.
    if let data = try? Data(contentsOf: TasksFile.url(home: home)), let feed = try? TasksFile.decoder().decode(TasksFeed.self, from: data) {
        let decodeMs = milliseconds(rounds: rounds) { _ = try? TasksFile.decoder().decode(TasksFeed.self, from: data) }
        let encodeMs = milliseconds(rounds: rounds) { _ = try? TasksFile.encoder().encode(feed) }
        print(String(format: "tasks.json: %.0f KB runs=%d  decode %.2f ms  encode %.2f ms", Double(data.count) / 1024, feed.runs.count, decodeMs, encodeMs))
    }

case "zstd-check":
    // Decode N real rollouts and compare against `zstd -dc` byte for byte.
    let rollouts = logs(under: userHome.appendingPathComponent(".codex/sessions"), suffix: ".jsonl.zst").sorted { $0.path > $1.path }
    var ok = 0, bad = 0, inBytes = 0, outBytes = 0, seconds = 0.0
    for url in rollouts.prefix(args.count > 1 ? Int(args[1]) ?? 20 : 20) {
        let data = try Data(contentsOf: url)
        var mine = Data()
        seconds += try milliseconds { mine = try Zstd.decompress(data) } / 1000
        inBytes += data.count
        outBytes += mine.count
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/zstd")
        p.arguments = ["-dc", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let ref = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if ref == mine { ok += 1 } else { bad += 1; print("MISMATCH", url.lastPathComponent, ref.count, mine.count) }
    }
    print("zstd-check files=\(ok + bad) ok=\(ok) bad=\(bad) in=\(inBytes) out=\(outBytes) decode=\(String(format: "%.3f", seconds))s throughput=\(String(format: "%.0f", Double(outBytes) / seconds / 1e6)) MB/s")

default:
    print("usage: HeadroomBench [scan [--cutoff EPOCH] [--parallel N] [--quiet] | incremental | zstd-check [N]]")
}
