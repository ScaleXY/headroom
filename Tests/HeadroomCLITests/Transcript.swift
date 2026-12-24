import Foundation
import Testing
@testable import HeadroomCLI
@testable import HeadroomKit

/// A temporary Headroom home on a fixed clock, and a terminal in it. A transcript is what is typed there and what must come of it:
///
///     $ task plan <<< {"tasks": [{"id": "a"}]}    a command as run r1 (`;`: several; `<<<`: what is piped in), which must succeed,
///     64$ PWD=/shop task adopt r1                 or exit with 64, here in an environment of its own instead (`X=`: without X)
///     $ hook Stop stop_hook_active=true --enforce a harness's hook, with its payload's fields (from session r1, unless it says)
///     $ tool update_task id=a action=start        a tool call to the MCP server (1: the answer is an error)
///     $ cat ~/x; write ~/y <<< text; link ~/y x   files; ~/ is the home everywhere
///     $ harness attempt.end attempt=agent:a       an event the app observed
///     +31m                                        time passes
///     says "a" "b"                                the last command printed these, in this order
///     omits "a"; starts "a"; ends "a"; silent
///     = a line                                    it printed this line, and (with any `=` lines that follow) nothing else
///     json providers.id=claude,codex              it printed a JSON object of which this holds
///     r1? run 50%; a done                         what the fold says of a run (`TaskRun.check`)
///     r1: last run.stop blocked=true; 3 events    what its journal holds: `last`, `first`, `has` or `lacks` an event with exactly these fields
final class Home: @unchecked Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-tasks-\(UUID().uuidString)", isDirectory: true)
    var now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    /// What the last command printed.
    private(set) var out = ""

    @discardableResult init(_ script: String = "", at location: SourceLocation = #_sourceLocation) {
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        play(script, at: location)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    func play(_ script: String, at location: SourceLocation = #_sourceLocation) {
        play(Scenario(testDescription: "", lines: script.split(separator: "\n").map { ($0, location) }))
    }

    func play(_ scenario: Scenario) {
        let lines = scenario.lines.map { ($0.text.trimmingPrefix(/\s+/).replacing("~/", with: url.path + "/"), $0.at) }
        var exact: [Substring] = []
        for (i, (line, at)) in lines.enumerated() {
            guard line.hasPrefix("= ") else { play(line, at); continue }
            exact.append(line.dropFirst(2))
            if i + 1 < lines.count, lines[i + 1].0.hasPrefix("= ") { continue }
            #expect(out == exact.joined(separator: "\n"), "\(out)", sourceLocation: at)
            exact = []
        }
    }

    private func play(_ line: Substring, _ at: SourceLocation) {
        let piped = line.firstRange(of: " <<< "), words = Script.words(line[..<(piped?.lowerBound ?? line.endIndex)])
        guard let verb = words.first else { return }
        let steps = words.dropFirst().split(separator: ";").map(Array.init), run = String(verb.dropLast())
        if verb.hasSuffix("$") {
            for step in steps {
                let code = type(step, stdin: piped.map { String(line[$0.upperBound...]) } ?? "")
                #expect(code == Int32(run) ?? 0, "\(step.joined(separator: " ")) printed \(out)", sourceLocation: at)
            }
        } else if verb.hasPrefix("+") {
            now += Script.seconds(verb.dropFirst())!
        } else if verb.hasSuffix("?") {
            guard let fold = fold(run) else { Issue.record("no run \(run)", sourceLocation: at); return }
            for step in steps { fold.check(step, "\(line)", at) }
        } else if verb.hasSuffix(":") {
            for step in steps { #expect(journal(run, step), "\(events(run).suffix(4).map { $0.facts() })", sourceLocation: at) }
        } else if verb == "silent" {
            #expect(out.isEmpty, sourceLocation: at)
        } else if verb == "json" {
            let object = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? NSDictionary
            (object ?? [:]).check(words.dropFirst(), "\(line):", at)
        } else {
            var rest = out[...]
            for text in words.dropFirst().map(Home.argument) {
                let found = rest.range(of: text)
                switch verb {
                case "says": #expect(found != nil, "\(line): \(out)", sourceLocation: at); rest = rest[(found?.upperBound ?? rest.startIndex)...]
                case "omits": #expect(found == nil, "\(line): \(out)", sourceLocation: at)
                case "starts": #expect(out.hasPrefix(text), "\(line): \(out)", sourceLocation: at)
                case "ends": #expect(out.hasSuffix(text), "\(line): \(out)", sourceLocation: at)
                default: Issue.record("what is \(line)?", sourceLocation: at)
                }
            }
        }
    }

    /// `"a b"` as JSON has it, or the word without its quotes.
    private static func argument(_ word: Substring) -> String { word.hasPrefix("\"") ? "\(Script.value(word))" : String(word.replacing("\"", with: "")) }

    private func type(_ words: [Substring], stdin: String) -> Int32 {
        let given = words.prefix { $0.contains(/^\w+=/) }, args = words.dropFirst(given.count).map(Home.argument)
        var env = ["NO_COLOR": "1", "HOME": url.path, "HEADROOM_RUN": given.isEmpty ? "r1" : nil].compactMapValues(\.self)
        for pair in given.map({ $0.split(separator: "=", maxSplits: 1) }) { env[String(pair[0])] = pair.count == 2 ? String(pair[1]) : nil }
        let fields = Script.fields(Array(words.dropFirst())).filter { !$0.key.hasPrefix("--") }
        let file = args.count > 1 ? URL(fileURLWithPath: args[1]) : url, files = FileManager.default
        out = ""
        switch args[0] {
        case "hook":
            let payload = ["hook_event_name": args[1], "session_id": "r1"].merging(fields) { $1 }, flags = args.drop { !$0.hasPrefix("--") }
            return run(["task", "hook"] + flags, env: given.isEmpty ? ["NO_COLOR": "1"] : env, stdin: jsonText(payload)!)
        case "tool":
            let call: [String: Any] = ["id": 1, "method": "tools/call", "params": ["name": args[1], "arguments": fields]]
            let code = run(["mcp"], env: env, stdin: jsonText(call)!), reply = try! JSONSerialization.jsonObject(with: Data(out.utf8)) as! NSDictionary
            out = (reply.value(forKeyPath: "result.content.text") as! [String])[0]
            return reply.value(forKeyPath: "result.isError") as! Bool ? 1 : code
        case "harness":
            let line = ["v": 1, "ts": now.formatted(.iso8601), "run": "r1", "src": "harness", "op": args[1]].merging(fields) { $1 }
            try! TaskJournal.append(TaskJournal.decode(Data(jsonText(line)!.utf8)), stream: .observed, home: url)
        case "cat":
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return 1 }
            out = text
        case "write", "link":
            try! files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if args[0] == "link" { try! files.createSymbolicLink(atPath: file.path, withDestinationPath: args[2]) } else {
                try! stdin.write(to: file.resolvingSymlinksInPath(), atomically: false, encoding: .utf8)
                try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
        default: return run(args, env: env, stdin: stdin)
        }
        return 0
    }

    @discardableResult
    func run(_ args: [String], env: [String: String] = ["NO_COLOR": "1", "HEADROOM_RUN": "r1"], stdin: String = "", clock: (() -> Date)? = nil) -> Int32 {
        let lines = Lines(), fixed = now
        defer { out = lines.all.joined(separator: "\n") }
        return HeadroomCLI.run(args, environment: env, output: lines.add, home: url, input: .data(Data(stdin.utf8)), now: clock ?? { fixed })
    }

    func ctx(env: [String: String] = ["HEADROOM_RUN": "r1"], out: @escaping (String) -> Void = { _ in }, clock: (() -> Date)? = nil) -> TaskContext {
        let fixed = now
        return TaskContext(home: url, environment: env, now: clock ?? { fixed }, output: out, style: Style(colors: false), input: .data(Data()))
    }

    func events(_ run: String = "r1") -> [TaskEvent] { TaskJournal.read(run: run, home: url) }
    func fold(_ run: String = "r1") -> TaskRun? { TaskFold.fold(events(run), now: now).first }

    private func journal(_ run: String, _ words: [Substring]) -> Bool {
        let events = events(run), fields = Script.fields(words)
        if words.last == "events" { return events.count == Int(words[0]) }
        func matches(_ event: TaskEvent) -> Bool {
            let facts = event.facts().mutableCopy() as! NSMutableDictionary
            facts.removeObjects(forKeys: ["v", "ts", "run"] + (fields["src"] == nil ? ["src"] : []))
            return facts.isEqual(to: fields.merging(["op": words[1]]) { $1 })
        }
        return switch words[0] {
        case "first": events.first.map(matches) ?? false
        case "last": events.last.map(matches) ?? false
        case "has": events.contains(where: matches)
        default: words[0] == "lacks" && !events.contains(where: matches)
        }
    }
}

/// Collects output across threads.
final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ s: String) { lock.withLock { items.append(s) } }
    var all: [String] { lock.withLock { items } }
}
