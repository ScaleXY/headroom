import Foundation
import HeadroomKit
import Testing
@testable import HeadroomCore

/// The harness's question, plan and limit tools, interrupts, and what counts as activity.
@Suite struct TaskObserverHarnessTests {
    // MARK: Questions

    @Test func aPendingQuestionWaitsUntilAnswered() async throws {
        let h = try ObserverHome(), s = h.session("q1")
        let long = String(repeating: "Which storage engine should the cache use for the long run? ", count: 10)
        let options = ["SQLite", "Plain files", String(repeating: "A very long option label ", count: 5), "D", "E", "F", "G", "H"]
        try s.write([s.launch(1, "tu0", "a0"), s.assistant(5, "m2", [Fx.ask("tq", [long: options, "Second?": ["Yes", "No"]])])])
        await h.scanned()
        let w = s.events.waits
        #expect(w.count == 1)
        let q = try #require(w.first)
        #expect(q.task == nil && q.attempt == nil && q.reason == .input && q.at == Fx.at(5))
        #expect((q.note?.count ?? 0) <= TaskQuestion.maxLength && q.note?.hasSuffix("(+1 more)") == true && q.note?.hasPrefix("Which storage engine") == true)
        #expect(q.options?.count == 6 && q.options?.first == "SQLite" && q.options!.allSatisfy { $0.count <= 60 })
        #expect(s.events.ops("run.resume").isEmpty)

        // A restart reads the saved state: the question isn't written again.
        let again = h.observer()
        try await s.append([s.user(6, [Fx.text("unrelated")])], ingest: again)
        #expect(s.events.waits.count == 1)

        // The answer comes back as the call's result: the run resumes.
        try await s.append([s.result(40, "tq", "User answered: SQLite", ["answers": ["x": "SQLite"]])], ingest: again)
        let ev = s.events
        #expect(ev.ops("run.resume").map(\.at) == [Fx.at(40)])
        #expect(ev.waits.count == 1)
        _ = await again.ingest(paths: [s.path])
        #expect(s.events.ops("run.resume").count == 1)
    }

    @Test func aPlanWaitingForApprovalAsks() async throws {
        let h = try ObserverHome(), s = h.session("q2")
        let plan = ["plan": "\n# Ship the settings pane\n\n1. Build it\n2. Test it", "planFilePath": "/x/plan.md"]
        try s.write([s.launch(1, "tu0", "a0"), s.assistant(5, "m2", [Fx.toolUse("tp", "ExitPlanMode", plan)])])
        await h.scanned()
        let q = try #require(s.events.waits.first)
        #expect(q.note == "Approve the plan? Ship the settings pane" && q.options == ["Approve", "Keep planning"])
        // The plan's file path is never written.
        #expect(!h.allBytes().contains("plan.md"))
    }

    @Test func aQuestionAnsweredBeforeItWasSeenIsNotWritten() async throws {
        let h = try ObserverHome(), s = h.session("q3")
        try s.write([s.launch(1, "tu0", "a0"), s.assistant(5, "m2", [Fx.ask("tq", ["Go ahead?": ["Yes", "No"]])]), s.result(9, "tq", "User answered: Yes")])
        await h.scanned()
        #expect(s.events.waits.isEmpty && s.events.ops("run.resume").isEmpty)
    }

    @Test func aSubagentsQuestionWaitsOnItsAttempt() async throws {
        let h = try ObserverHome(), s = h.session("q4"), a = s.agent("a1")
        try s.write([s.launch(1, "tu1", "a1")])
        try a.write([a.assistant(3, "x1", [Fx.ask("tq", ["Which port?": ["8080", "9090"]])])])
        let o = await h.scanned()
        let q = try #require(s.events.waits.first)
        #expect(q.attempt == "agent:a1" && q.task == nil && q.note == "Which port?" && q.options == ["8080", "9090"])
        try await a.append([a.result(30, "tq", "8080")], ingest: o)
        let ev = s.events
        #expect(ev.activity("agent:a1").last?.at == Fx.at(30))
        #expect(ev.ops("run.resume").isEmpty && ev.waits.count == 1)
    }

    /// A Codex plan of three steps in the given states.
    private func codexPlan(_ s: Double, _ call: String, _ statuses: [String], _ extra: [String: Any] = [:]) -> String {
        let plan = zip(["Read the code", "Change it", "Test it"], statuses).map { ["step": $0, "status": $1] }
        return Fx.codexCall(s, "update_plan", call, extra.merging(["plan": plan]) { $1 })
    }

    @Test func aCodexQuestionAndPlan() async throws {
        let h = try ObserverHome(), rollout = h.codex("cq")
        let question: [String: Any] = ["id": "q", "header": "Mode", "question": "Fast or careful?",
                                       "options": [["label": "Fast", "description": "d"], ["label": "Careful", "description": "d"]]]
        try rollout.write(Fx.codexStart("cq1", user: "Plan the work") + [
            codexPlan(2, "call_p", ["completed", "in_progress", "pending"], ["explanation": "Steps"]),
            Fx.codexOutput(2.1, "call_p", "Plan updated"),
            Fx.codexCall(3, "request_user_input", "call_q", ["questions": [question]]),
        ])
        let o = await h.scanned()
        var ev = h.events("cq1")
        let plan = try #require(ev.mirrors.last)
        #expect(plan.tool == "codex-plan" && plan.items.map(\.title) == ["Read the code", "Change it", "Test it"])
        #expect(plan.items.map(\.status) == [.completed, .inProgress, .pending])
        #expect(ev.metas.first?.cwd == Fx.cwd && ev.metas.first?.harness == "codex")
        let q = try #require(ev.waits.first)
        #expect(q.note == "Fast or careful?" && q.options == ["Fast", "Careful"] && q.attempt == nil)

        let more = [Fx.codexOutput(50, "call_q", #"{"answers":{"q":"Fast"}}"#), codexPlan(51, "call_p2", ["completed", "completed", "in_progress"])]
        try await rollout.append(more, ingest: o)
        ev = h.events("cq1")
        #expect(ev.ops("run.resume").map(\.at) == [Fx.at(50)])
        #expect(ev.mirrors.count == 2 && ev.mirrors.last?.items.map(\.status) == [.completed, .completed, .inProgress])
        // Ids follow the item, not the update.
        #expect(ev.mirrors[0].items.map(\.id) == ev.mirrors[1].items.map(\.id))
    }

    @Test func aCodexAsyncQuestionIsAnsweredByTheNextMessage() async throws {
        let h = try ObserverHome(), rollout = h.codex("ca")
        try rollout.write(Fx.codexStart("ca1", user: "Do it") + [
            Fx.codexCall(2, "update_plan", "p", ["plan": [["step": "One", "status": "in_progress"], ["step": "Two", "status": "pending"]]]),
            Fx.codexCall(3, "request_user_input_async", "qa", ["questions": [["title": "Keep the old API?", "options": ["Keep", "Drop"]]]]),
            Fx.codexOutput(3.2, "qa", #"{"status":"sent"}"#),
            Fx.codexEvent(4, "task_complete"),
        ])
        let o = await h.scanned()
        #expect(h.events("ca1").waits.first?.note == "Keep the old API?" && h.events("ca1").waits.first?.options == ["Keep", "Drop"])
        try await rollout.append([Fx.codexEvent(60, "task_started"), Fx.codexUser(60.1, "Keep")], ingest: o)
        #expect(h.events("ca1").ops("run.resume").contains { $0.at == Fx.at(60) })
    }

    // MARK: Plans

    @Test func aTodoListIsMirroredAndMakesARun() async throws {
        let h = try ObserverHome(), s = h.session("p1"), single = h.session("p0")
        let list: KeyValuePairs = ["Read the code": "completed", "Write the parser": "in_progress", "Add tests": "pending"]
        try s.write([
            s.user(0, "build it"),
            s.assistant(1, "m1", [Fx.todos("t1", list)]),
            s.result(1.5, "t1", "Todos have been modified successfully"),
            s.assistant(2, "m2", [Fx.todos("t2", list)]),
        ])
        // One item is no plan.
        try single.write([single.assistant(1, "m1", [Fx.todos("t1", ["Only this": "pending"])])])
        let o = await h.scanned()
        #expect(h.runs() == ["p1"])
        var ev = s.events
        #expect(ev.mirrors.count == 1 && ev.ops("plan.mirror").first?.at == Fx.at(1))
        let first = try #require(ev.mirrors.first)
        #expect(first.tool == "todo" && first.items.map(\.status) == [.completed, .inProgress, .pending])
        #expect(Set(first.items.map(\.id)).count == 3 && first.items.allSatisfy { TaskPath.isValid($0.id) })
        #expect(ev.attempt("session:p1") != nil && ev.metas.count == 1)

        let next: KeyValuePairs = ["Read the code": "completed", "Write the parser": "completed", "Add tests": "in_progress"]
        try await s.append([s.assistant(30, "m3", [Fx.todos("t3", next)])], ingest: o)
        ev = s.events
        #expect(ev.mirrors.count == 2 && ev.mirrors[1].items.map(\.status) == [.completed, .completed, .inProgress])
        #expect(ev.mirrors[1].items.map(\.id) == first.items.map(\.id))
    }

    @Test func tasksAreMirroredWithTheirOwnIds() async throws {
        let h = try ObserverHome(), s = h.session("p2")
        let created = ["Survey", "Build", "Ship"].enumerated().flatMap { i, title in
            [s.assistant(Double(i * 2 + 1), "c\(i)", [Fx.toolUse("tc\(i)", "TaskCreate", ["subject": title, "description": "d", "activeForm": "Doing"])]),
             s.result(Double(i * 2) + 1.5, "tc\(i)", "Task #\(i + 1) created successfully", ["task": ["id": "\(i + 1)", "subject": title]])]
        }
        try s.write(created + [s.assistant(8, "u1", [Fx.toolUse("tu1", "TaskUpdate", ["taskId": "1", "status": "in_progress"])]),
                               s.assistant(9, "u2", [Fx.toolUse("tu2", "TaskUpdate", ["taskId": "3", "status": "deleted"])])])
        await h.scanned()
        let plan = try #require(s.events.mirrors.last)
        #expect(plan.tool == "tasks" && plan.items.map(\.id) == ["1", "2"] && plan.items.map(\.title) == ["Survey", "Build"])
        #expect(plan.items.map(\.status) == [.inProgress, .pending])
    }

    @Test func aSubagentsPlanIsIgnored() async throws {
        let h = try ObserverHome(), s = h.session("p3"), a = s.agent("a1")
        try s.write([s.launch(1, "tu1", "a1")])
        try a.write([a.assistant(3, "x1", [Fx.todos("t1", ["A": "pending", "B": "pending"])])])
        await h.scanned()
        #expect(s.events.mirrors.isEmpty && s.events.attempt("agent:a1") != nil)
    }

    @Test func theDesktopPlanToolStepsAndTheAppIsTheHost() async throws {
        let h = try ObserverHome(), s = h.session("p4")
        func desktop(_ t: Double, _ id: String, _ input: [String: Any], tool: String = "update_plan") -> String {
            s.assistant(t, "m" + id, [Fx.toolUse("tu" + id, "mcp__ccd_turn__" + tool, input)], extra: ["entrypoint": "claude-desktop"])
        }
        let items = [["content": "Look around", "status": "in_progress"], ["content": "Change it", "status": "pending"],
                     ["content": "Check it", "status": "pending"]]
        try s.write([desktop(1, "1", ["items": items, "scope": "first_task"]), desktop(2, "2", ["advance": true])])
        let o = await h.scanned()
        var ev = s.events
        #expect(ev.mirrors.last?.tool == "desktop-plan" && ev.mirrors.last?.items.map(\.status) == [.completed, .inProgress, .pending])
        #expect(ev.metas.last?.host == TaskObserver.desktopHost && ev.metas.last?.cwd == Fx.cwd)
        // Changes read in one batch are written as one list.
        #expect(ev.mirrors.count == 1)
        try await s.append([desktop(3, "3", ["done": [2], "start": 3])], ingest: o)
        try await s.append([desktop(4, "w", ["recap": "Done"], tool: "wrap_up")], ingest: o)
        ev = s.events
        try #require(ev.mirrors.count == 3)
        #expect(ev.mirrors[1].items.map(\.status) == [.completed, .completed, .inProgress])
        #expect(ev.mirrors[2].items.allSatisfy { $0.status == .completed })
        #expect(Set(ev.mirrors.map { $0.items.map(\.id) }).count == 1)
    }

    @Test func aTerminalSessionHasNoHost() async throws {
        let h = try ObserverHome(), s = h.session("p5")
        try s.write([s.launch(1, "tu0", "a0")])
        await h.scanned()
        let m = try #require(s.events.metas.first)
        #expect(m.host == nil && m.cwd == Fx.cwd && m.project == "demo")
    }

    // MARK: Interrupts and errors

    /// The files of the foreground agent that the call "tfg" started. Claude Code can write them after the call.
    private func writeForegroundAgent(of s: Transcript) throws {
        let fg = s.agent("fg")
        try fg.writeMeta("Foreground job", call: "tfg")
        try fg.write([fg.says(4, "f1", "working", tokens: 5)])
    }

    @Test func anInterruptStopsTheRunAndCutsOffForegroundAgents() async throws {
        let h = try ObserverHome(), s = h.session("i1"), bg = s.agent("bg")
        try s.write([s.launch(1, "tbg", "bg"), s.assistant(3, "m2", [Fx.agentCall("tfg", "Foreground job")])])
        try writeForegroundAgent(of: s)
        try bg.write([bg.says(4, "b1", "working", tokens: 5)])
        let o = await h.scanned()
        #expect(s.events.ops("run.stop").isEmpty)

        try await s.append([s.user(20, [Fx.text("[Request interrupted by user for tool use]")])], ingest: o)
        let ev = s.events
        #expect(ev.ops("run.stop").map(\.at) == [Fx.at(20)])
        #expect(ev.end("agent:fg") == .interrupted && ev.end("agent:bg") == nil)

        try await s.append([s.user(30, "try again"), s.says(31, "m3", "On it")], ingest: o)
        #expect(s.events.ops("run.resume").count == 1)
    }

    @Test func anInterruptBeforeTheMetaFileIsReadStillCutsTheAgentOff() async throws {
        let h = try ObserverHome(), s = h.session("i2")
        try s.write([s.launch(1, "tbg", "bg"), s.assistant(3, "m2", [Fx.agentCall("tfg", "Foreground job")]),
                     s.user(20, [Fx.text("[Request interrupted by user]")])])
        let o = await h.scanned()
        // The agent's files show up afterwards and link to the call that was cut off.
        try writeForegroundAgent(of: s)
        _ = await o.ingest(paths: [s.agent("fg").path])
        #expect(s.events.end("agent:fg") == .interrupted)
    }

    @Test func typedTextAboutInterruptsIsNotAnInterrupt() async throws {
        let h = try ObserverHome(), s = h.session("i3")
        try s.write([
            s.launch(1, "tbg", "bg"),
            s.user(5, "why did you print [Request interrupted by user] earlier?"),
            s.assistant(6, "m2", [Fx.toolUse("tb", "Bash", ["command": "ls"])]),
            s.result(7, "tb", "log: [Request interrupted by user]"),
        ])
        await h.scanned()
        #expect(s.events.ops("run.stop").isEmpty)
    }

    @Test func anErrorWithoutAnAgentIDEndsTheLinkedAgent() async throws {
        let h = try ObserverHome(), s = h.session("e1"), a = s.agent("a1")
        try s.write([s.assistant(1, "m1", [Fx.agentCall("tu1", "Job")])])
        try a.writeMeta("Job", call: "tu1")
        try a.write([a.says(2, "x1", tokens: 5)])
        let o = await h.scanned()
        #expect(s.events.end("agent:a1") == nil)
        try await s.append([s.result(9, "tu1", "Error: the agent crashed", error: true)], ingest: o)
        #expect(s.events.end("agent:a1") == .error)
    }

    // MARK: Binding, activity, limits

    @Test func theSameBriefToTwoProvidersBindsEachChildToItsOwn() async throws {
        let h = try ObserverHome(), s = h.session("d1"), k = h.session("k2"), brief = TaskObserverTests.brief
        try s.write([
            s.assistant(1, "m1", [Fx.delegateCall("tcx", "Codex side", task: brief, provider: "codex_main")]),
            s.assistant(2, "m2", [Fx.delegateCall("tcl", "Claude side", task: brief, provider: "claudeAgent")]),
        ])
        // The Codex child starts after both delegates: by time alone it would bind to the later, Claude one.
        try h.codex("dx").write([Fx.codexMeta(4, "cx-child"), Fx.codexEvent(4.1, "task_started"), Fx.codexUser(4.2, Fx.delegated(brief)),
                                 Fx.codexTokens(10, input: 100, cached: 0, output: 10)])
        try k.write([k.user(5, [Fx.text(Fx.delegated(brief))]), k.says(6, "c1", tokens: 5)])
        let o = await h.scanned()
        #expect(await o.boundChildren == ["cx-child", "k2"])
        let ev = s.events
        #expect(ev.tokens("delegate:tcx") == 110)
        #expect(ev.tokens("delegate:tcl") == 10)
    }

    @Test func toolResultsCountAsActivity() async throws {
        let h = try ObserverHome(), s = h.session("w1")
        h.clock.now = Fx.at(1000)
        try s.write([s.launch(1, "tu0", "a0"), s.assistant(2, "m2", [Fx.toolUse("tb", "Bash", ["command": "make"])])])
        let o = await h.scanned()
        // A fifteen-minute command's result is the session at work.
        h.clock.now = Fx.at(1100)
        try await s.append([s.result(900, "tb", String(repeating: "output ", count: 2000))], ingest: o)
        #expect(s.events.activity("session:w1").last?.at == Fx.at(900))
    }

    @Test func aForegroundAgentAtWorkIsItsSessionAtWork() async throws {
        let h = try ObserverHome(), s = h.session("w2"), fg = s.agent("fg")
        try s.write([s.assistant(1, "m1", [Fx.agentCall("tfg", "Long job")])])
        try fg.writeMeta("Long job", call: "tfg")
        try fg.write([fg.says(600, "f1", tokens: 5)])
        await h.scanned()
        #expect(s.events.activity("session:w2").last?.at == Fx.at(600))
    }

    /// The events of a declared Codex run whose rollout holds a started turn and the given lines.
    private func codexRun(_ id: String, _ lines: [String]) async throws -> [TaskEvent] {
        let h = try ObserverHome()
        try h.declare(id, "fix")
        try h.codex(id).write(Fx.codexStart(id) + lines)
        await h.scanned()
        return h.events(id)
    }

    @Test func codexToolOutputCountsAsActivity() async throws {
        let ev = try await codexRun("cw1", [Fx.codexOutput(700, "c1", "long build output")])
        #expect(ev.activity("session:cw1").last?.at == Fx.at(700))
    }

    @Test func aUsageLimitWaits() async throws {
        let h = try ObserverHome(), s = h.session("l1"), a = s.agent("a1")
        let note = "You've hit your session limit · resets 3pm (Somewhere)"
        func limit(_ at: Double, _ id: String, in t: Transcript) -> String {
            let message: [String: Any] = ["id": id, "role": "assistant", "model": "<synthetic>", "stop_reason": "stop_sequence",
                                          "content": [Fx.text(note)], "usage": ["input_tokens": 0, "output_tokens": 0]]
            return t.assistant(at, id, [], extra: ["isApiErrorMessage": true, "error": "rate_limit", "apiErrorStatus": 429, "message": message])
        }
        try s.write([s.launch(1, "tu1", "a1"), limit(5, "lim1", in: s), limit(6, "lim2", in: s)])
        try a.write([a.says(2, "x1", tokens: 5), limit(4, "lim0", in: a)])
        let o = await h.scanned()
        var w = s.events.waits.filter { $0.reason == .limit }
        #expect(w.count == 2)
        let run = try #require(w.first { $0.attempt == nil })
        #expect(run.task == nil && run.note == note && run.at == Fx.at(5))
        #expect(w.contains { $0.attempt == "agent:a1" && $0.at == Fx.at(4) })
        // The limit message is no activity of the session's: nothing at 5 or 6 can clear it.
        #expect(!s.events.activity("session:l1").contains { $0.at >= Fx.at(5) })
        // After more work, a new limit is a new wait.
        try await s.append([s.says(100, "m9", "Back", tokens: 3), limit(200, "lim3", in: s)], ingest: o)
        w = s.events.waits.filter { $0.reason == .limit && $0.attempt == nil }
        #expect(w.map(\.at) == [Fx.at(5), Fx.at(200)])
    }

    @Test func aCodexUsageLimitWaits() async throws {
        let ev = try await codexRun("cl1", [
            Fx.codexEvent(5, "error", #","message":"You've hit your usage limit.","codex_error_info":"usage_limit_exceeded""#),
            Fx.codexEvent(5.5, "task_complete", #","error":{"codex_error_info":"usage_limit_exceeded","message":"limit"}"#),
        ])
        let w = ev.waits.filter { $0.reason == .limit }
        #expect(w.count == 1 && w.first?.attempt == nil && w.first?.note == "Usage limit reached")
        #expect(ev.ops("run.stop").count == 1)
    }

    @Test func aCodexInterruptStops() async throws {
        let ev = try await codexRun("ci1", [Fx.codexEvent(9, "turn_aborted", #","reason":"interrupted""#)])
        #expect(ev.ops("run.stop").map(\.at) == [Fx.at(9)])
    }

    // MARK: Saved state

    @Test func stateSavedBeforeThisPassStillDecodes() throws {
        // Version-1 keys only, as the first pass wrote them.
        let old: [String: Any] = [
            "version": 1, "prunedAt": 0.0, "metaRuns": ["s1"], "delegateTasks": [:] as [String: String],
            "files": ["/x/s1.jsonl": ["role": "session", "session": "s1", "inode": 1, "offset": 10, "mtime": 5.0, "recentKeys": [] as [Int], "sawText": true]],
            "sessions": ["s1": ["id": "s1", "harness": "claude-code", "startedAt": 1.0, "lastAt": 2.0, "tokens": 3, "aborted": false, "spawned": true,
                                "out": ["run": "s1", "activityAt": 2.0] as [String: Any], "outStopped": false] as [String: Any]],
            "attempts": ["agent:a1": ["key": "agent:a1", "kind": "agent", "session": "s1", "startedAt": 1.0, "lastAt": 2.0, "tokens": 0,
                                      "out": [:] as [String: Any]] as [String: Any]],
            "spawns": ["tu1": ["tool": "agent", "spawner": "session:s1", "session": "s1", "at": 1.0] as [String: Any]],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: old, format: .binary, options: 0)
        let state = try PropertyListDecoder().decode(ObserverState.self, from: data)
        #expect(state.sessions["s1"]?.spawned == true && state.sessions["s1"]?.question == nil && state.pendingCalls.isEmpty)
        #expect(state.spawns["tu1"]?.resultAt == nil && state.attempts["agent:a1"]?.out.question == nil)
    }

    @Test func questionAndPlanTextIsTrimmed() {
        #expect(HarnessText.clip("a\n\n  b   c", 10) == "a b c")
        #expect(HarnessText.clip(String(repeating: "x", count: 200), 120).count == 120)
        #expect(HarnessText.firstLine("\n\n## **Plan:** do it\nmore") == "Plan:** do it")
        #expect(HarnessText.limitNote("Claude AI usage limit reached|1760000000") == "Claude AI usage limit reached")
        #expect(TaskObserver.planStatus("canceled") == .cancelled && TaskObserver.planStatus("weird") == .pending)
    }
}
