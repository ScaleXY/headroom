import Foundation
import Testing
@testable import HeadroomCLI
@testable import HeadroomKit

/// The allowance commands, on a snapshot the app wrote: Claude with plenty left but a short session, Codex getting tight.
@Suite(.serialized) struct CLITests {
    static let now = Date(timeIntervalSince1970: 1_792_500_000)
    static func at(_ hours: Double) -> Date { now.addingTimeInterval(hours * 3600) }

    static func snapshot(blocked: Bool = false, pid: Int32 = getpid()) -> Snapshot {
        let used = blocked ? 1 : 0.84
        let claude = ProviderSnapshot(
            id: .claude, plan: "ULTRA", readingAt: now.addingTimeInterval(-120), source: "api",
            weekly: WeeklySnapshot(label: nil, used: 0.18, left: 0.82, resetsAt: at(20), windowHours: 168, state: "plenty", multiple: 6.9, cells: 4,
                                   hourglass: true, runsOutAt: nil, unusedAtReset: 0.80,
                                   verdict: VerdictSnapshot(title: "Plenty available", primary: "Spend it before it renews tomorrow at 6 AM.", secondary: "At today's pace, 80% renews unused.")),
            session: SessionSnapshot(used: used, left: 1 - used, resetsAt: at(0.8), level: blocked ? "blocked" : "amber"),
            blocked: blocked ? BlockedSnapshot(by: "session", detail: nil, until: at(0.8)) : nil, weekCostUSD: 412, planMultiple: 8.9)
        let tight = WeeklySnapshot(label: nil, used: 0.41, left: 0.59, resetsAt: at(96), windowHours: 168, state: "tight", multiple: 1.0, cells: 3, hourglass: false,
                                   runsOutAt: at(75), unusedAtReset: nil, verdict: VerdictSnapshot(title: "Getting tight", primary: "Runs out Friday 4 PM at today's pace.", secondary: ""))
        return Snapshot(generatedAt: now, appVersion: "test", appPID: pid, providers: [
            claude,
            ProviderSnapshot(id: .codex, plan: "PRO", readingAt: now.addingTimeInterval(-60), source: "appServer", weekly: tight,
                             credits: CreditsSnapshot(available: 3, nextExpiry: at(72), expiringSoon: 1)),
        ])
    }

    static func home(_ snapshot: Snapshot = snapshot()) throws -> Home {
        let h = Home()
        h.now = now
        try SnapshotFile.encoder().encode(snapshot).write(to: h.url.appendingPathComponent("snapshot.json"))
        return h
    }

    @Test(arguments: Scenario.all(#"""
        the summary matches the mockup's layout
            $ HEADROOM_RUN= --color                         # NO_COLOR wins
            says "Claude  🟦🟦🟦🟦⬛   82% · renews in 20h ⏳" "↳ plenty · 80% renews unused at this rate" "↳ ⚠ 5-hour session 16% left · resets"
            says "Codex   🟨🟨🟨⬛⬛   59% · renews in 4d" "↳ tight · runs out" "21h early" "↳ ⏳ 1 reset credit lapses in 3d"
            omits "\u001b["
            $ NO_COLOR= --color
            says "\u001b[38;2;"
        JSON carries liveness and the schema
            $ --json
            json schema=1 stale=false age_seconds=0 providers.id=claude,codex
        status lines
            $ statusline --format plain
            = Claude 🟦🟦🟦🟦⬛ 82% ⏱48m  Codex 🟨🟨🟨⬛⬛ 59%
            $ NO_COLOR= statusline --format tmux
            says "#[fg=#FFC248]⏱48m#[default]"
            $ NO_COLOR= statusline --color
            says "\u001b[38;2;255;194;72m⏱48m"
            $ NO_COLOR= statusline --format sketchybar
            says ⏱48m
            omits "\u001b[" "#["
            $ statusline --format plain --provider codex
            = Codex 🟨🟨🟨⬛⬛ 59%
            $ statusline --format=plain --provider=codex
            = Codex 🟨🟨🟨⬛⬛ 59%
        a status line adds its session's run, which Claude Code pipes in
            $ task plan <<< [{"id": "api", "children": [{"id": "schema"}, {"id": "tests", "steps": 4}]}]
            $ task done api/schema; task progress api/tests --step 1
            $ statusline --format plain --provider codex
            = Codex 🟨🟨🟨⬛⬛ 59%  ▤ 62% ▶1
            $ CLAUDE_CODE_SESSION_ID=sess task wait a --for input
            $ HEADROOM_RUN= statusline --provider codex <<< {"session_id": "sess", "model": {}}
            ends "▤ 0% ⏸input"
            $ HEADROOM_RUN=unknown statusline --format plain --provider codex
            = Codex 🟨🟨🟨⬛⬛ 59%
        waiting when nothing is blocked
            $ wait --json
            says "\"blocked_by\":null"
        usage
            $ --help
            says "usage: headroom"
            64$ frobnicate; wait --timeout soon; wait --timeout=soon; wait --provider=bogus
        """#))
    func allowance(_ scenario: Scenario) throws { try Self.home().play(scenario) }

    @Test func waitingWhileClaudeIsBlocked() throws {
        let h = try Self.home(Self.snapshot(blocked: true))
        h.play(#"""
            $ wait --timeout 1s; wait --provider=codex --timeout=0s     # Codex still has capacity
            2$ wait --provider=claude --timeout=0s
            """#)
        let start = Date()
        #expect(h.run(["wait", "--provider", "claude", "--timeout", "1s", "--json"], clock: Date.init) == 2)
        #expect(Date().timeIntervalSince(start) < 5 && h.out.contains(#""blocked_by":"session""#))
    }

    @Test func waitWakesWhenTheSnapshotClearsTheBlock() async throws {
        let h = try Self.home(Self.snapshot(blocked: true)), url = h.url.appendingPathComponent("snapshot.json"), lines = Lines()
        after(0.4) {
            var s = Self.snapshot()
            s.generatedAt = Date()
            try? SnapshotFile.encoder().encode(s).write(to: url, options: .atomic)
        }
        let code = await offPool {
            HeadroomCLI.run(["wait", "--provider", "claude", "--timeout", "10s"], environment: ["NO_COLOR": "1"],
                            output: lines.add, snapshotURL: url, now: Date.init)
        }
        #expect(code == 0 && lines.all.first?.contains("waiting on the 5-hour session") == true)
    }

    @Test func geminiIsAProviderLikeTheOthers() throws {
        var s = Self.snapshot()
        s.providers.append(ProviderSnapshot(id: .gemini, plan: "PRO", source: "cliUsage", weekly: s.provider(.codex)?.weekly,
                                            blocked: BlockedSnapshot(by: "weekly", detail: nil, until: nil)))
        try Self.home(s).play(#"""
            $ statusline --format plain --provider gemini
            = Gemini 🟨🟨🟨⬛⬛ 59% ⏸
            2$ wait --provider gemini --timeout 0 --json
            = {"provider":"gemini","blocked_by":"weekly","until":null}
            """#)
    }

    @Test func creditLineCountsOnlyTheSoonestExpiry() throws {
        var s = Self.snapshot()
        s.providers[1].credits = CreditsSnapshot(available: 3, nextExpiry: Self.at(0.85), nextExpiryCount: 1, expiringSoon: 2)
        let h = try Self.home(s)
        #expect(h.run([]) == 0 && h.out.contains("↳ ⏳ 1 reset credit lapses in 51m"))
    }

    @Test func anAppThatIsGoneMakesItStale() throws { try Self.home(Self.snapshot(pid: 999_999)).play("$ --json\njson stale=true") }

    @Test func noSnapshotExitsThree() {
        let h = Home("3$ --json; statusline; wait")
        #expect(h.run([]) == 3)
    }

    @Test func snapshotStaysSmall() throws { #expect(try SnapshotFile.encoder().encode(Self.snapshot()).count <= 4096) }

    /// What the summary says of the 5-hour session; nothing while it is idle, or where an older app gave no outlook.
    @Test func sessionForecastLines() {
        let summary = Summary(style: Style(colors: false), now: Self.now, calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US"))
        func line(used: Double, resets hours: Double?, _ outlook: String?, runsOut: Double? = nil, left: Double? = nil) -> String? {
            summary.sessionLine(SessionSnapshot(used: used, left: 1 - used, resetsAt: hours.map(Self.at), level: "normal", outlook: outlook,
                                                runsOutAt: runsOut.map(Self.at), leftAtReset: left))
        }
        let runsOut = line(used: 0.5, resets: 3, "runs_out", runsOut: 1, left: 0)
        #expect(runsOut?.contains("5-hour session 50% left · runs out ~") == true && runsOut?.hasSuffix("2h early") == true)
        #expect(line(used: 0.2, resets: 1, "comfortable", left: 0.6)?.hasSuffix("~60% spare at this rate") == true)
        #expect(line(used: 0, resets: nil, "idle") == nil)
        #expect(line(used: 0.2, resets: 1, nil) == nil)
    }
}

/// `headroom wait --run`.
@Suite(.serialized) struct RunWaitTests {
    @Test(arguments: Scenario.all(#"""
        it returns at once when the run is finished
            $ task add a --title A; task done a; wait --run r1
            says "▶ r1 · done · 100%"
            $ wait --run r1 --json
            says "\"state\":\"done\""
        it times out while the run goes on, whichever way the flags are written
            $ task start a
            2$ wait --run nobody --timeout 0s; wait --run r1 --timeout 0s; wait --run=r1 --timeout=0s
            says "timed out"
            64$ wait --run r1 --until soon; wait --run r1 --timeout never; wait --run r1 --timeout inf; wait --run r1 --timeout nan
        --until attention also returns on a question, or when it's your turn
            $ task start a; task wait a --for input; wait --run r1 --until attention
            2$ wait --run r1 --timeout 0s                   # still not done
            $ task start a --run r2; hook Stop session_id=r2; wait --run r2 --until attention
            says "your turn"
        """#))
    func waits(_ scenario: Scenario) { Home().play(scenario) }

    /// `nil`: it wakes when the run finishes.
    @Test(arguments: ["1s", nil]) func itSleepsUntilTheRunFinishesOrTheTimeout(timeout: String?) async {
        let h = Home("$ task start a"), start = Date()
        if timeout == nil { after(0.4) { _ = TaskCommand.run(["done", "a"], ctx: h.ctx(clock: Date.init)) } }
        let code = await offPool { h.run(["wait", "--run", "r1", "--timeout", timeout ?? "20s"], clock: Date.init) }
        #expect(code == (timeout == nil ? 0 : 2) && Date().timeIntervalSince(start) < (timeout == nil ? 10 : 5))
        h.play("says \"waiting on run r1\" \(timeout == nil ? "done" : "\"timed out\"")")
    }

    /// `inf` would trap in the kqueue timeout and `nan` spin for ever.
    @Test func timeoutsAreFiniteAndFitATimespec() {
        for bad in ["inf", "nan", "infs", "nanh", "1e400", "1e400d", "-inf"] { #expect(WaitCommand.parseDuration(bad) == nil, "\(bad)") }
        for (text, seconds) in ["90s": 90.0, "45m": 2700, "2d": 172_800, "15": 15] { #expect(WaitCommand.parseDuration(text) == seconds, "\(text)") }
        #expect(WaitCommand.parseDuration("1e30h").map { $0 <= Double(Int32.max) } == true)
    }
}

@Suite(.serialized) struct MCPTests {
    @Test(arguments: Scenario.all(#"""
        the tools declare, update and read tasks, and every write answers with the run's percent and what is open
            $ tool plan_tasks title="Via MCP" tasks=[{"id":"api","title":"API","effort":"l","children":[{"id":"tests","steps":3}]},{"id":"docs","importance":"optional"}]
            says "[hr:r1:api/tests]"
            $ tool update_task id=api/tests action=progress step=1/3 note=first
            starts "api/tests 1/3 · run "
            says "open: api/tests"
            $ tool update_task id=docs action=done evidence=written
            starts "✓ docs done · run "
            $ tool update_task id=extra action=add title=Extra effort=2
            starts "[hr:r1:extra] added · run "
            $ tool get_tasks
            json runs.id=r1 runs.title="Via MCP" runs.nodes.id=api,api/tests,docs,extra runs.nodes.state=running,running,done,planned
            json runs.nodes.steps.done=nil,1,nil,nil runs.nodes.steps.total=nil,3,nil,nil runs.nodes.effort=8,4,4,2
            $ tool update_task ids=["api/tests","extra"] action=done evidence="all green"
            starts "✓ api/tests, extra done"
            $ tool task_status
            starts "run r1 \"Via MCP\""
            says "\napi " "\nextra "
            $ tool task_guide
            says "which are you"
            $ tool update_task id=api action=skip                       # its children are all closed
            starts "⊘ api skipped"
        the checks are the command line's
            $ tool plan_tasks tasks=[{"id":"api","children":[{"id":"tests"}]}]
            1$ tool update_task id=api/tests action=explode; tool update_task id=api/tests action=wait
            1$ tool update_task id=other:x action=start                 # no run from a typo, nor a task
            other: 0 events
            1$ tool update_task id=api/tset action=start
            says "Did you mean api/tests?"
            1$ tool update_task id=new action=add
            says --title
            1$ tool update_task id=api/tests action=start note=dropped?
            says "start doesn't use note"
            1$ HEADROOM_RUN= tool update_task id=x action=start         # no run id anywhere
        callers fill lists they don't use with []
            $ tool update_task action=start id=a ids=[]
            says "started a"
            1$ tool update_task action=start ids=[]
            $ tool update_task action=done id=zz ids=["a"]
            says "a done"
        """#))
    func tools(_ scenario: Scenario) { Home().play(scenario) }

    @Test func theAllowance() throws {
        Home("1$ tool get_headroom\nsays no")
        try CLITests.home().play("$ tool get_headroom\njson schema=1")
    }

    /// One session: a line in, at most a line out.
    @Test func handshakeAndErrors() throws {
        let session: [(request: String, reply: String?)] = [
            (#"{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}}"#,
             "id=1 result.protocolVersion=2025-06-18 result.serverInfo.name=headroom result.capabilities.keys=tools"),
            (#"{"jsonrpc": "2.0", "method": "notifications/initialized"}"#, nil),
            (#"{"jsonrpc": "2.0", "id": "p", "method": "ping"}"#, "id=p result="),
            (#"{"jsonrpc": "2.0", "id": 3, "method": "tools/list"}"#,
             "result.tools.name=get_headroom,get_tasks,task_status,task_guide,plan_tasks,update_task result.tools.inputSchema.type=object,object,object,object,object,object"),
            ("", nil),
            ("garbage", "id=null error.code=-32700"), ("{not json", "id=null error.code=-32700"),
            // JSON that isn't a request object is an invalid request, not a parse error.
            ("[]", "id=null error.code=-32600"), (#"[{"jsonrpc": "2.0", "id": 1, "method": "ping"}]"#, "id=null error.code=-32600"),
            (#"{"jsonrpc": "2.0", "id": 4, "method": "resources/list"}"#, "error.code=-32601"),
            (#"{"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "nope"}}"#, "error.code=-32602"),
            (#"{"jsonrpc": "2.0", "id": 6, "method": "initialize", "params": {"protocolVersion": "1999-01-01"}}"#, "result.protocolVersion=2025-06-18"),
        ]
        let h = Home()
        #expect(h.run(["mcp"], stdin: session.map { $0.request + "\n" }.joined()) == 0)
        let replies = h.out.split(separator: "\n"), expected = session.filter { $0.reply != nil }
        try #require(replies.count == expected.count, "\(h.out)")
        for (reply, (request, checks)) in zip(replies, expected) {
            let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? NSDictionary
            (object ?? [:]).check(checks!.split(separator: " "), "\(request): \(reply)", #_sourceLocation)
        }
    }
}
