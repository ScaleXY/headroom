import Foundation
import Testing
@testable import HeadroomKit

/// A run told as a script: a moment per line, its time, then what happened at it or (`?`) what the fold says by then (`TaskRun.check`).
///
///     a question waits for its answer
///         0       add a b effort=4; start a; session to=10m rate=100
///         10m+1   wait a for=input "Which database?"
///         15m?    run waiting needs_input tokens=60000; a wait_reason=input; b planned !stale
///
/// Events are `VERB [ID …] [field=value …] ["text"]`, one per id. Fields are the journal's own names; `TL.verbs` says which op a
/// verb is, who writes it (unless `src=`) and which field its text fills. `to=` repeats one every minute (or `every=`) until then;
/// `rate=` and `base=` set its tokens from the time. `session` is the orchestrator's activity, `mirror 1=pending` the harness's plan.
/// `with tpu= stale= abandon=` folds with those thresholds from there on in the line.
extension Scenario {
    @discardableResult func play() -> TL { lines.reduce(into: TL()) { $0.play($1.text, at: $1.at) } }
}

/// A run's events, on a clock in seconds from `t0`.
struct TL {
    static let t0 = Script.t0
    static func t(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    static let verbs: [String: (op: String, source: String, text: String)] = [
        "meta": ("run.meta", "agent", "title"),
        "add": ("task.add", "agent", "title"),
        "start": ("task.start", "agent", ""),
        "progress": ("task.progress", "agent", "note"),
        "wait": ("task.wait", "agent", "note"),
        "asks": ("task.wait", "hook", "note"),
        "done": ("task.done", "agent", "evidence"),
        "fail": ("task.fail", "agent", "reason"),
        "skip": ("task.skip", "agent", "reason"),
        "cancel": ("task.cancel", "agent", "reason"),
        "spawn": ("attempt.upsert", "harness", "title"),
        "activity": ("attempt.activity", "harness", ""),
        "finished": ("attempt.end", "harness", ""),
        "crashed": ("attempt.end", "harness", ""),
        "stop": ("run.stop", "hook", ""),
        "resume": ("run.resume", "hook", ""),
        "end": ("run.end", "hook", ""),
        "mirror": ("plan.mirror", "harness", ""),
        "hide": ("run.hide", "user", ""),
        "abandon": ("run.abandon", "user", "reason"),
    ]
    /// What a verb says besides its op.
    static let implied = ["asks": ["for": "input"], "finished": ["outcome": "ok"], "crashed": ["outcome": "error"]]

    var events: [TaskEvent] = []

    init(_ events: [TaskEvent] = []) { self.events = events }
    init(_ script: String, at location: SourceLocation = #_sourceLocation) { script.split(separator: "\n").forEach { play($0, at: location) } }

    func fold(_ now: TimeInterval, _ with: [String: Double] = [:]) -> TaskRun {
        TaskFold.fold(events, now: TL.t(now), staleAfter: with["stale"] ?? TaskFold.defaultStaleAfter, tokensPerEffortUnit: with["tpu"],
                      abandonAfter: with["abandon"] ?? TaskFold.defaultAbandonAfter).first!
    }

    mutating func play(_ line: some StringProtocol, at location: SourceLocation = #_sourceLocation) {
        let words = Script.words(line)
        guard !words.isEmpty else { return }
        let time = Script.seconds(words[0].prefix { $0 != "?" })!, steps = words.dropFirst().split(separator: ";").map(Array.init)
        guard words[0].hasSuffix("?") else { return steps.forEach { add($0, at: time) } }
        var run = fold(time)
        for step in steps {
            if step[0] == "with" { run = fold(time, Script.fields(step).compactMapValues(Script.seconds)) } else { run.check(step, "\(line)", location) }
        }
    }

    private mutating func add(_ words: [Substring], at start: TimeInterval) {
        let name = words[0] == "session" ? "activity" : String(words[0]), verb = TL.verbs[name]!
        var ids = words.dropFirst().filter { !$0.contains("=") && !$0.hasPrefix("\"") }.map { String($0) as String? }
        if words[0] == "session" {
            ids = ["session:1"]
            if !events.contains(where: { $0.op.attempt?.key == "session:1" }) { add(["spawn", "session:1", "kind=session"], at: start) }
        }
        var line: [String: Any] = ["src": verb.source, "run": "r1", "ts": "2027-01-15T08:00:00Z", "op": verb.op]
        line.merge(TL.implied[name] ?? [:]) { $1 }
        if let text = words.first(where: { $0.hasPrefix("\"") }) { line[verb.text] = Script.value(text) }
        line.merge(Script.fields(words)) { $1 }
        if name == "mirror", line["items"] == nil {
            line["items"] = words.dropFirst().map { $0.split(separator: "=") }.map { ["id": "\($0[0])", "title": "Step \($0[0])", "status": "\($0[1])"] }
        }
        let until = line["to"].flatMap(Script.seconds) ?? start, rate = line["rate"] as? Int, base = line["base"] as? Int
        for time in stride(from: start, through: until, by: line["every"] as? Double ?? 60) {
            if rate != nil || base != nil { line["tokens"] = (base ?? 0) + Int(time) * (rate ?? 0) }
            for id in ids.isEmpty ? [nil] : ids {
                if let id { line[verb.op.hasPrefix("attempt") ? "attempt" : "task"] = id }
                var event = try! TaskJournal.decoder().decode(TaskEvent.self, from: JSONSerialization.data(withJSONObject: line))
                event.at = TL.t(time)
                events.append(event)
            }
        }
    }
}

extension TaskEvent.Op {
    var attempt: TaskEvent.AttemptSpec? { if case .attempt(let a) = self { a } else { nil } }
}

/// A temporary folder with a run's event files.
final class Home: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-kit-\(UUID().uuidString)", isDirectory: true)
    deinit { try? FileManager.default.removeItem(at: url) }

    func append(_ tl: TL, to stream: TaskJournal.Stream = .journal) throws { try TaskJournal.append(tl.events, stream: stream, home: url) }
    func read(_ run: String = "r1") -> [TaskEvent] { TaskJournal.read(run: run, home: url) }
    func file(_ stream: TaskJournal.Stream) -> URL { TaskJournal.url(run: "r1", stream: stream, home: url) }
    func attribute(_ key: FileAttributeKey, _ file: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: file.path)[key] as? Int }
}
