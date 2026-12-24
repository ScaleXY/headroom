import Foundation
import Testing
@testable import HeadroomKit

/// What is on disk: the journal's lines and `tasks.json`, both ways, with fields and values from older and newer versions.
@Suite struct TaskCodingTests {
    static let allOps: [TaskEvent.Op] = [
        .meta(title: "Refactor", project: "headroom", harness: "claude-code"),
        .add(.init(id: "api/tests", title: "Tests", effort: 8, importance: .critical, steps: 5)),
        .add(.init(id: "x")),
        .start(task: "api/tests"),
        .progress(task: "api/tests", step: 2, total: 5, fraction: 0.4, note: "halfway"),
        .wait(task: "api/tests", attempt: nil, reason: .input, note: "permission"),
        .wait(task: nil, attempt: "agent:a", reason: .limit, note: nil),
        .wait(task: nil, attempt: nil, reason: .dependency, note: nil),
        .done(task: "api/tests", evidence: "42 pass"),
        .fail(task: "api", reason: "broken"),
        .fail(task: "a", reason: "x", instead: "b"),
        .skip(task: "docs", reason: nil),
        .cancel(task: "docs", reason: "dropped"),
        .attempt(.init(key: "agent:a", kind: .delegate, agentType: "Explore", model: "m", provider: "openai", tag: "api", parentKey: "session:1", title: "Look")),
        .activity(attempt: "agent:a", at: TL.t(5), tokens: 1234),
        .activity(attempt: "agent:a", at: nil, tokens: nil),
        .attemptEnd(attempt: "agent:a", outcome: .error),
        .stop(blocked: true), .stop(blocked: false), .resume, .end,
    ]
    /// A line as written before sessions had titles, and one with them.
    static let meta = [
        #"{"harness":"codex","op":"run.meta","project":"headroom","run":"r1","src":"harness","ts":"2026-11-12T10:00:00.000Z","v":1}"#,
        #"{"branch":"main","harness":"codex","op":"run.meta","project":"headroom","repo":"ScaleXY/headroom","run":"r1","session_title":"Improve run titles","src":"harness","ts":"2026-11-12T10:00:00.000Z","v":1}"#,
    ]

    func text(_ value: some Encodable) throws -> String { String(decoding: try TasksFile.encoder().encode(value), as: UTF8.self) }
    func decoded<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T { try TasksFile.decoder().decode(type, from: Data(json.utf8)) }

    @Test func eventsRoundTrip() throws {
        let events = Self.allOps.enumerated().map { TaskEvent(at: TL.t(Double($0.offset) + 0.125), run: "r1", source: .hook, op: $0.element) }
        let lines = try events.map(TaskJournal.line)
        #expect(TaskJournal.decode(Data(lines.joined())) == events)
        #expect(String(decoding: lines[1], as: UTF8.self) == #"{"effort":8,"importance":"critical","op":"task.add","run":"r1","src":"hook","steps":5,"task":"api/tests","title":"Tests","ts":"2027-01-15T08:00:01.125Z","v":1}"# + "\n")
    }

    @Test func runMetadataKeepsItsWireFormat() throws {
        let events = TaskJournal.decode(Data(Self.meta.joined(separator: "\n").utf8))
        #expect(events.map(\.op) == [
            .meta(title: nil, project: "headroom", harness: "codex"),
            .meta(title: nil, project: "headroom", harness: "codex", sessionTitle: "Improve run titles", repo: "ScaleXY/headroom", branch: "main"),
        ])
        #expect(try events.map { String(decoding: try TaskJournal.line($0), as: UTF8.self) } == Self.meta.map { $0 + "\n" })
    }

    @Test func unknownLinesAreSkippedOneByOne() {
        let events = TaskJournal.decode(Data("""
        {"v":1,"ts":"2027-01-15T08:00:00Z","run":"r1","src":"agent","op":"task.add","task":"a","title":"A"}
        {"v":2,"ts":"2027-01-15T08:00:01.000Z","run":"r1","src":"agent","op":"task.teleport","task":"a"}
        not json at all
        {"v":2,"ts":"2027-01-15T08:00:02.000Z","run":"r1","src":"robot","op":"task.start","task":"a","colour":"blue","nested":{"x":[1,2]}}

        {"v":1,"ts":"2027-01-15T08:00:03.000Z","run":"r1","op":"task.done","task":"a"}
        {"v":1,"ts":"2027-01-15T08:00:04.000Z","run":"r1","op":"task.progr
        """.utf8))
        #expect(events.map(\.op.name) == ["task.add", "task.start", "task.done"])
        #expect(events[1].source == .agent) // an unknown source falls back
        TL(events).fold(1e8).check("a done")
    }

    @Test func foldedOutputRoundTrips() throws {
        let run = TL("""
        0   meta project=headroom harness=claude-code "Refactor"; add api importance=critical; add api/a steps=3
        1   spawn k tag=api/a
        2   progress api/a step=1 "n"
        3   activity k tokens=99
        """).fold(4)
        let feed = TasksFeed(generatedAt: TL.t(4), writerPID: 123, runs: [run]), json = try text(feed)
        #expect(try decoded(json) == feed)
        for field in [#""schema":1"#, #""writer_pid":123"#, #""generated_at":"2027-01-15T08:00:04Z""#, #""must_haves":"#, #""scope_changes":"#,
                      #""started_at":"#, #""in_flight":"#, #""attempts":{"active":1,"count":1,"#] {
            #expect(json.contains(field), "\(field)")
        }
        // Unknown enum values from a newer writer don't break the read.
        let future = json.replacing(#""state":"running""#, with: #""state":"teleporting""#)
        #expect(try decoded(future, as: TasksFeed.self).runs.first?.state == .running)
        #expect([999_999, getpid()].map { TasksFile.writerIsAlive(TasksFeed(generatedAt: TL.t(0), writerPID: $0, runs: [])) } == [false, true])
    }

    /// Feeds from before a field was written still read: what it would have said, or nothing.
    @Test func olderFeedsStillDecode() throws {
        let observed = "0 spawn session:1 kind=session\n1 spawn agent:a parent=session:1\n"
        let runs = [TL(observed + "5 add api").fold(10), TL(observed).fold(10), TL("0 add a b; session to=20m; done a\n1201 stop").fold(1300)]
        for run in runs {
            var json = try JSONSerialization.jsonObject(with: TasksFile.encoder().encode(run)) as! [String: Any]
            for key in ["has_declared_tasks", "left", "turn_ended_at", "turn_seconds", "jobs"] { json[key] = nil }
            var old = run
            old.turnEndedAt = nil
            old.turnSeconds = nil
            #expect(try decoded(String(decoding: JSONSerialization.data(withJSONObject: json), as: UTF8.self)) == old)
            #expect(try decoded(text(run)) == run)
        }
        #expect(runs.map(\.hasDeclaredTasks) == [true, false, true] && runs[2].turnEndedAt == TL.t(1201) && runs[2].state == .stopped)
    }

    @Test func oldTaskRunJSONDecodesAndIdentifiersArentTitles() throws {
        var run: TaskRun = try decoded(#"""
        {"id":"run1","title":"run1","project":"headroom","started_at":"2026-11-12T10:00:00Z",
         "updated_at":"2026-11-12T10:00:00Z","state":"running","stale":false,
         "progress":{"done":0,"in_flight":0,"estimate":0},"must_haves":{"done":0,"total":0},"tokens":0,"scope_changes":0,"nodes":[]}
        """#)
        run.check("run session_title=nil repo=nil branch=nil best_title=nil")
        for id in [run.id, UUID().uuidString] {
            run.sessionTitle = id
            #expect(run.bestTitle == nil)
        }
    }

    @Test(arguments: Scenario.all(#"""
    metadata folds field by field, and the session's title names the run
        0   meta project=headroom harness=codex session_title=Initial repo=old/repo branch=old-branch
        2   meta session_title="Fix\ttitles" repo=ScaleXY/\#(String(repeating: "r", count: 450))
        3   meta branch=" main\n"
        8?  run best_title="Fix titles" agent_title=nil repo=ScaleXY/\#(String(repeating: "r", count: 391))… branch=main
        1   meta "Declared title"
        8?  run best_title="Declared title" session_title="Fix titles"
    """#)) func metadata(_ s: Scenario) throws {
        let run = s.play().fold(8)
        #expect(try decoded(text(run)) == run)
    }

    /// The fallback a build without `you` lands on is the calm "dependency".
    @Test func anOlderReaderReadsYoursAsADependency() throws {
        #expect(try decoded(#"["you","someday"]"#, as: [TaskWaitReason].self) == [.you, .dependency])
        #expect(TaskWaitReason.fallback == .dependency && TaskWaitReason(rawValue: "someday") == nil)
    }

    @Test func journalFilesAppendConcurrently() throws {
        let home = Home(), note = String(repeating: "x", count: 3000)
        let workers = (0..<8).map { w in TL((0..<50).map { "\($0) progress w\(w) step=\($0) steps=50 \"\(note)\"\n" }.joined()) }
        DispatchQueue.concurrentPerform(iterations: 8) { try? home.append(workers[$0]) }
        #expect(home.read().count == 400)
        #expect(try home.attribute(.posixPermissions, home.file(.journal)) == 0o600)
        #expect(try home.attribute(.posixPermissions, TaskJournal.directory(.journal, home: home.url)) == 0o700)
        try home.append(TL("0 end run=r2"), to: .observed)
        #expect(TaskJournal.runs(home: home.url) == ["r1", "r2"] && TaskJournal.readAll(home: home.url).count == 401)
        #expect(TaskJournal.runs(home: home.url, modifiedSince: Date().addingTimeInterval(3600)).isEmpty)
        #expect(throws: TaskJournal.BadRunID.self) { try home.append(TL("0 end run=../x")) }
    }

    @Test func textIsCleaned() {
        #expect(["  \n\t ", "ok", nil].map(TaskText.note) == [nil, "ok", nil])
        #expect(TaskText.title("ok") == "ok" && TaskText.title(nil) == nil && TaskText.title("a\u{2066}b\u{2069}") == "ab")
        #expect(TaskText.options((1...11).map(String.init)) == (1...10).map(String.init))
    }

    @Test func pathsFitTwoHundredCharacters() {
        #expect([200, 201].map { TaskPath.isValid(String(repeating: "a", count: $0)) } == [true, false])
    }
}
