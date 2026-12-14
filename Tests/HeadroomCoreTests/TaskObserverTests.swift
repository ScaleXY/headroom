import Foundation
import HeadroomKit
import Testing
@testable import HeadroomCore

@Suite struct TaskObserverTests {
    static let secretPrompt = "Please refactor the payment module SECRET-PROMPT-7731 carefully"
    static let brief = "Implement the retry queue for the sync engine. Keep the public API unchanged, add tests for backoff, and report the files you touched."

    @Test func sessionWithTwoAgentsOneNested() async throws {
        let h = try ObserverHome(), s = h.session("s1"), a = s.agent("a1"), b = s.agent("b1")
        try s.write([
            s.user(0, "hello SECRET-TYPED-1"),
            s.assistant(1, "m1", tokens: 100, [Fx.agentCall("tu1", "Survey the API", prompt: Self.secretPrompt)]),
            s.result(2, "tu1", "Async agent launched", ["status": "async_launched", "agentId": "a1", "resolvedModel": "claude-sonnet-5-5"]),
            s.says(3, "m2", "Started.", tokens: 10, stop: "end_turn"),
        ])
        try a.writeMeta("Survey the API", call: "tu1")
        try a.write([a.user(2, Self.secretPrompt), a.launch(4, "tu2", "b1", "Read the schema", prompt: "look at /Users/someone/secret/path", tokens: 300)])
        try b.writeMeta("Read the schema", call: "tu2")
        try b.write([b.says(6, "y1", "done", tokens: 40, stop: "end_turn")])

        let o = await h.scanned(since: Fx.at(-86400))
        let ev = s.events
        #expect(h.runs() == ["s1"])
        #expect(ev.metas.map(\.project) == ["demo"] && ev.metas.map(\.harness) == ["claude-code"])
        #expect(ev.attempt("session:s1")?.kind == .session)
        let spec = try #require(ev.attempt("agent:a1"))
        #expect(spec.parentKey == "session:s1" && spec.title == "Survey the API" && spec.model == "claude-sonnet-5-5" && spec.provider == "claude")
        #expect(ev.attempt("agent:b1")?.parentKey == "agent:a1")
        // b1's transcript ended its turn: it's done. a1 is still going, and the orchestrator stopped.
        #expect(ev.end("agent:b1") == .ok && ev.end("agent:a1") == nil)
        #expect(ev.ops("run.stop").count == 1)

        let run = try #require(s.run)
        #expect(run.nodes.map(\.id) == ["~agent-a1", "~agent-b1"])
        #expect(run.node("~agent-b1").parent == "~agent-a1")
        #expect(run.state == .running && !run.hasDeclaredTasks)

        // The orchestrator replies again: resumed.
        try await s.append([s.says(60, "m3", "Checking", tokens: 5)], ingest: o)
        #expect(s.events.ops("run.resume").count == 1)
    }

    @Test func metaFinishedFlippingEndsTheAgent() async throws {
        let h = try ObserverHome(), s = h.session("s2"), a = s.agent("a1")
        try s.write([s.launch(1, "tu1", "a1", "Long job")])
        try a.writeMeta("Long job", call: "tu1")
        try a.write([a.says(5, "x1", "working", tokens: 10)])
        let o = await h.scanned()
        #expect(s.events.end("agent:a1") == nil)
        #expect(await o.needsPolling)
        try a.writeMeta("Long job", call: "tu1", finished: true)
        _ = await o.poll()
        let ev = s.events
        #expect(ev.end("agent:a1") == .ok)
        // It ended when its transcript last moved.
        #expect(ev.ops("attempt.end").last?.at == Fx.at(5))
        #expect(await !o.needsPolling)
    }

    @Test func anErrorResultFailsTheAgent() async throws {
        let h = try ObserverHome(), s = h.session("s3")
        try s.write([
            s.assistant(1, "m1", [Fx.agentCall("tu1", "Foreground job"), Fx.agentCall("tu2", "Background job", prompt: "q")]),
            s.result(2, "tu2", "launched", ["status": "async_launched", "agentId": "a2"]),
            s.result(9, "tu1", "it broke", error: true, ["status": "completed", "agentId": "a1"]),
            s.notification(12, call: "tu2", status: "killed"),
        ])
        await h.scanned()
        let ev = s.events
        #expect(ev.end("agent:a1") == .error && ev.end("agent:a2") == .error)
        // The orchestrator is still in its turn: a run with no plan isn't over until it ends one.
        #expect(try #require(s.run).state == .running)
        try await s.append([s.says(13, "m2", "Both failed.", stop: "end_turn")])
        await h.scanned()
        let run = try #require(s.run)
        #expect(run.state == .failed || run.state == .partial)
    }

    @Test func aCatchUpScanStillCountsWorkingTime() async throws {
        let h = try ObserverHome(), s = h.session("s20")
        // Forty minutes of work, a twenty-minute gap, then five more, all read in one scan.
        let work = Array(stride(from: 60.0, through: 2400, by: 60)) + stride(from: 3600.0, through: 3900, by: 60)
        try s.write([s.launch(0, "tu1", "a1", "Job")] + work.map { s.says($0, "w\($0)", tokens: 10) })
        await h.scanned()
        let run = try #require(s.run)
        #expect(run.time.working >= 44 * 60 && run.time.working <= 47 * 60, "working \(run.time.working / 60)m")
    }

    @Test func tokensAreCountedOncePerMessage() async throws {
        let h = try ObserverHome(), s = h.session("s4")
        // One message written as three lines (thinking, text, tool use), each repeating the usage.
        try s.write([s.assistant(1, "m1", tokens: 100, [["type": "thinking", "thinking": ""]]),
                     s.says(1.1, "m1", "ok", tokens: 100),
                     s.assistant(1.2, "m1", tokens: 100, [Fx.agentCall("tu1", "Job")]),
                     s.result(2, "tu1", "launched", ["status": "async_launched", "agentId": "a1"]),
                     s.says(3, "m2", "next", tokens: 7)])
        await h.scanned()
        // input + output of each message; cache reads don't count.
        #expect(s.events.tokens("session:s4") == 214)
    }

    /// A session that launched agent a1 under the given label, and a1 at work.
    private func taggedAgent(_ h: ObserverHome, _ session: String, _ description: String, prompt: String = "go") throws -> Transcript {
        let s = h.session(session), a = s.agent("a1")
        try s.write([s.launch(1, "tu1", "a1", description, prompt: prompt)])
        try a.write([a.says(3, "x1", tokens: 5)])
        return a
    }

    @Test func aTaggedAgentLandsInTheTagsRunAndTask() async throws {
        let h = try ObserverHome()
        try h.declare("plan9", "api/tests")
        _ = try taggedAgent(h, "s5", "Write tests [hr:plan9:api/tests]")
        await h.scanned()
        let spec = try #require(h.events("plan9").attempt("agent:a1"))
        #expect(spec.tag == "plan9:api/tests" && spec.title == "Write tests")
        #expect(h.events("s5").attempt("agent:a1") == nil)
        let run = try #require(h.fold("plan9"))
        #expect(run.node("api/tests").attempts.count == 1 && run.node("api/tests").state == .running)
        // The spawning session put nothing in its own run, so it isn't one.
        #expect(!h.runs().contains("s5"))
    }

    @Test func aTagForARunNobodyDeclaredIsIgnored() async throws {
        let h = try ObserverHome()
        // A brief that only explains the tag syntax must not invent a run called RUN.
        _ = try taggedAgent(h, "s5b", "Explain tags", prompt: "put [hr:RUN:PATH] in the description")
        await h.scanned()
        #expect(!h.runs().contains("RUN"))
        let spec = try #require(h.events("s5b").attempt("agent:a1"))
        #expect(spec.tag == nil && spec.title == "Explain tags")
    }

    @Test func anAgentWhoseRunChangesIsClosedInTheRunItLeaves() async throws {
        let h = try ObserverHome()
        let a = try taggedAgent(h, "s5c", "Write tests [hr:late1:api/tests]")
        let o = await h.scanned()
        // Nobody has declared late1 yet: the agent sits in its session's run.
        #expect(h.fold("s5c")?.nodes.contains { $0.attempts.active == 1 } == true)
        try h.declare("late1", "api/tests")
        try await a.append([a.says(40, "x2", tokens: 5)], ingest: o)
        #expect(h.fold("late1")?.node("api/tests").state == .running)
        // No ghost left running behind it.
        #expect(h.fold("s5c")?.nodes.contains { $0.attempts.active > 0 } == false)
    }

    @Test func aDelegateBindsToItsCodexChild() async throws {
        let h = try ObserverHome(), s = h.session("s6"), rollout = h.codex("c1")
        try s.write([
            s.assistant(1, "m1", [Fx.delegateCall("tu1", "Retry queue", task: Self.brief)]),
            s.result(2, "tu1", [Fx.text(#"{"taskId":"node:dt:abc","childThreadId":"thread:x","status":"running"}"#)]),
        ])
        try rollout.write([Fx.codexMeta(3, "c1-child"), Fx.codexEvent(3.1, "task_started"),
                           Fx.codexUser(3.2, "<environment_context>…</environment_context>", kind: "environments.environment_context"),
                           Fx.codexUser(3.3, Fx.delegated(Self.brief.replacingOccurrences(of: " ", with: "  "))),
                           Fx.codexTokens(20, input: 5000, cached: 4000, output: 300)])
        let o = await h.scanned()
        let ev = s.events
        let spec = try #require(ev.attempt("delegate:tu1"))
        #expect(spec.kind == .delegate && spec.title == "Retry queue" && spec.model == "gpt-6.1" && spec.provider == "codex")
        #expect(spec.agentType == "implementation")
        #expect(await o.boundChildren == ["c1-child"])
        #expect(!h.runs().contains("c1-child"))
        #expect(ev.tokens("delegate:tu1") == 1300)
        #expect(ev.end("delegate:tu1") == nil)

        try await rollout.append([Fx.codexEvent(40, "task_complete")], ingest: o)
        #expect(s.events.end("delegate:tu1") == .ok)
        #expect(await o.summary().delegatesBound == 1)
    }

    @Test func aDelegateBindsToItsClaudeChildWhoseAgentNestsUnderIt() async throws {
        let h = try ObserverHome(), s = h.session("s7"), k = h.session("k1"), z = k.agent("z1")
        try s.write([
            s.assistant(1, "m1", [Fx.delegateCall("tu1", "Retry queue", task: Self.brief, provider: "claudeAgent")]),
            s.result(2, "tu1", [Fx.text(#"{"taskId":"node:dt:def","status":"running"}"#)]),
        ])
        try k.write([
            k.user(3, [Fx.text(Fx.delegated(Self.brief))]),
            k.assistant(4, "c1", tokens: 50, [Fx.agentCall("tu9", "Check the tests")]),
            k.result(5, "tu9", "launched", ["status": "async_launched", "agentId": "z1"]),
        ])
        try z.write([z.says(6, "z", tokens: 5)])
        let o = await h.scanned()
        let ev = s.events
        #expect(ev.attempt("delegate:tu1")?.provider == "claude")
        #expect(ev.attempt("agent:z1")?.parentKey == "delegate:tu1")
        let bound = await o.boundChildren
        #expect(!h.runs().contains("k1") && bound == ["k1"])
        let run = try #require(s.run)
        #expect(run.node("~agent-z1").parent == "~delegate-tu1")

        // T3 Code tells the parent it finished; the child's own turn end agrees.
        try await k.append([k.says(30, "c2", "Done", stop: "end_turn")])
        try await s.append([s.user(31, "Delegated task node:dt:def (Retry queue) [completed]:\nUNIT: …")])
        _ = await o.ingest(paths: [k.path, s.path])
        #expect(s.events.end("delegate:tu1") == .ok)
    }

    @Test func aWaitedDelegateEndsFromItsOwnResult() async throws {
        let h = try ObserverHome(), s = h.session("s8b")
        // mode "wait": the outcome comes back in the call's result, and no message to the parent follows.
        try s.write([
            s.assistant(1, "m1", [Fx.delegateCall("tu1", "Audit", task: "Audit the change with care please, all of it", provider: "zcode_acp"),
                                  Fx.delegateCall("tu2", "Build", task: "Build the other half of it with care, all of it", provider: "zcode_acp")]),
            s.result(2, "tu1", [Fx.text(#"{"taskId":"node:dt:w1","status":"completed","workState":"result_available"}"#)]),
            s.result(3, "tu2", [Fx.text(#"{"taskId":"node:dt:w2","status":"interrupted"}"#)]),
        ])
        await h.scanned()
        #expect(s.events.end("delegate:tu1") == .ok)
        #expect(s.events.end("delegate:tu2") == .error)
    }

    @Test func anUnboundDelegateEndsFromTheParentAndAsksQuestions() async throws {
        let h = try ObserverHome(), s = h.session("s8")
        try h.declare("s8", "audit")
        try s.write([
            s.assistant(1, "m1", [Fx.delegateCall("tu1", "Audit [hr:s8:audit]", task: "Audit the GLM side of things with care please, all of it",
                                                  provider: "zcode_acp")]),
            s.result(2, "tu1", [Fx.text(#"{"taskId":"node:dt:ghi","status":"running"}"#)]),
            s.user(10, "Delegated task node:dt:ghi asked a question and is still working. Read it with t3_pending_request action read"),
        ])
        let o = await h.scanned()
        let ev = s.events
        let spec = try #require(ev.attempt("delegate:tu1"))
        #expect(spec.provider == nil && spec.tag == "s8:audit" && spec.title == "Audit")
        #expect(ev.ops("task.wait").count == 1)
        #expect(s.run?.node("audit").state == .waiting)
        try await s.append([s.user(50, "Delegated task node:dt:ghi (Audit) [failed]:\nIt could not finish.")], ingest: o)
        #expect(s.events.end("delegate:tu1") == .error)
        #expect(await o.summary().delegatesBound == 0)
    }

    @Test func aWorkflowAndItsAgents() async throws {
        let h = try ObserverHome(), s = h.session("s9")
        try s.write([
            s.assistant(1, "m1", [Fx.toolUse("tw", "Workflow", ["script": "export const meta = {}"])]),
            s.result(2, "tw", "launched", ["status": "async_launched", "runId": "wf_1", "workflowName": "verify", "taskId": "t1",
                                           "transcriptDir": "/somewhere"]),
        ])
        for (id, done) in [("w1", true), ("w2", false)] {
            let a = s.agent(id, folder: "subagents/workflows/wf_1")
            try a.writeMeta("check-" + id, type: "workflow-subagent")
            try a.write([a.says(3, "w-" + id, tokens: 20)] + (done ? [a.assistant(8, "w2-" + id, [Fx.toolUse("so", "StructuredOutput", [:])])] : []))
        }
        let o = await h.scanned()
        var ev = s.events
        #expect(ev.attempt("workflow:wf_1")?.title == "verify" && ev.attempt("workflow:wf_1")?.kind == .workflow)
        #expect(ev.attempt("agent:w1")?.parentKey == "workflow:wf_1" && ev.attempt("agent:w1")?.title == "check-w1")
        #expect(ev.end("agent:w1") == .ok && ev.end("agent:w2") == nil)
        #expect(await o.needsPolling)
        // The workflow's result file appears when it ends; its unfinished agents end with it.
        try h.logs.write(".claude/projects/p/s9/workflows/wf_1.json", Fx.json(["runId": "wf_1", "status": "killed"]))
        _ = await o.poll()
        ev = s.events
        #expect(ev.end("workflow:wf_1") == .error && ev.end("agent:w2") == .error)
        let run = try #require(s.run)
        #expect(run.node("~agent-w1").parent == "~workflow-wf_1")
    }

    @Test func aPlainChatProducesNothing() async throws {
        let h = try ObserverHome(), s = h.session("s10")
        try s.write([s.user(0, "what's 2+2"), s.says(1, "m1", "4", tokens: 10, stop: "end_turn")])
        try h.codex("x").write(Fx.codexStart("cx1", user: "hi") + [Fx.codexEvent(2, "task_complete")])
        let report = await h.observer().scan(since: Fx.t0)
        #expect(report.events == 0 && report.filesRead == 2)
        #expect(h.runs().isEmpty)
    }

    @Test func aSessionWithAJournalButNoSpawnsIsObserved() async throws {
        let h = try ObserverHome(), s = h.session("s11")
        try h.declare("s11", "build")
        try s.write([s.user(0, "go"), s.says(1, "m1", "ok", tokens: 10, stop: "end_turn")])
        try h.declare("cx2", "fix")
        try h.codex("y").write(Fx.codexStart("cx2", user: nil) + [Fx.codexTokens(2, input: 100, cached: 0, output: 10), Fx.codexEvent(3, "task_complete")])
        await h.scanned()
        let ev = s.events
        #expect(ev.attempt("session:s11") != nil && ev.ops("run.meta").count == 1 && ev.ops("run.stop").count == 1)
        let cx = h.events("cx2")
        #expect(cx.attempt("session:cx2")?.provider == "codex" && cx.ops("run.stop").count == 1)
        #expect(cx.metas.first?.harness == "codex")
    }

    @Test func cursorsSurviveARestartWithoutRewriting() async throws {
        let h = try ObserverHome(), s = h.session("s12")
        try s.write([s.launch(1, "tu1", "a1", "Job")])
        let first = await h.observer().scan(since: Fx.t0)
        #expect(first.events > 0)
        let before = s.events.count
        // A new observer reads the saved state: the same files give nothing new.
        let again = h.observer()
        #expect(await !again.isFresh)
        let second = await again.ingest(paths: [s.path])
        #expect(second.events == 0 && second.bytes == 0 && s.events.count == before)
        h.clock.now += 60
        try await s.append([s.notification(9, call: "tu1", status: "completed")], ingest: again)
        let ev = s.events
        #expect(ev.end("agent:a1") == .ok && ev.ops("attempt.upsert").filter { $0.op == ev.ops("attempt.upsert")[0].op }.count == 1)
    }

    @Test func activityIsThrottled() async throws {
        let h = try ObserverHome(), s = h.session("s13"), a = s.agent("a1")
        try s.write([s.launch(1, "tu1", "a1", "Job")])
        try a.write([a.says(3, "x1", tokens: 10)])
        let o = await h.scanned()
        func activities() -> Int { s.events.activity("agent:a1").count }
        #expect(activities() == 1)
        // Read 5, 12 and 20 seconds later.
        for (i, wait) in [5.0, 7, 8].enumerated() {
            h.clock.now += wait
            try await a.append([a.says(10 + Double(i), "x\(i + 2)", tokens: 10)], ingest: o)
        }
        #expect(activities() == 1)
        #expect(await o.needsPolling)
        h.clock.now += 15
        _ = await o.poll()
        #expect(activities() == 2)
        // The end always carries the last activity with it.
        h.clock.now += 1
        try await a.append([a.says(30, "x9", "done", tokens: 10, stop: "end_turn")], ingest: o)
        #expect(activities() == 3 && s.events.end("agent:a1") == .ok)
    }

    @Test func nothingTypedAndNoPathIsWritten() async throws {
        let h = try ObserverHome(), s = h.session("s14"), a = s.agent("a1")
        try s.write([
            s.user(0, "my typed words SECRET-TYPED-2"),
            s.assistant(1, "m1", [Fx.agentCall("tu1", "Survey", prompt: Self.secretPrompt),
                                  Fx.delegateCall("tu2", "Retry queue", task: Self.brief + " SECRET-TASK-3")]),
            s.result(2, "tu1", "output SECRET-OUTPUT-4", ["status": "async_launched", "agentId": "a1", "prompt": Self.secretPrompt]),
            s.result(3, "tu2", [Fx.text(#"{"taskId":"node:dt:p","status":"running","summary":"SECRET-OUTPUT-5"}"#)]),
        ])
        try a.write([a.user(2, Self.secretPrompt), a.assistant(3, "x", tokens: 5, [Fx.toolUse("b", "Bash", ["command": "cat /etc/SECRET-INPUT-6"])])])
        await h.scanned()
        let bytes = h.allBytes()
        #expect(!bytes.isEmpty)
        // The working folder goes on `run.meta` only (it stays on this Mac); nothing else carries a path.
        let metas = s.events.metas
        #expect(!metas.isEmpty && metas.allSatisfy { $0.cwd == Fx.cwd })
        let rest = bytes.replacingOccurrences(of: #""cwd":"\#(Fx.cwd)""#, with: "")
        for secret in ["SECRET", "/Users", "someone", "code/demo", "payment", "retry queue for the sync", h.logs.url.path, "codex_someone"] {
            #expect(!rest.contains(secret), "wrote \(secret)")
        }
        // The observer's own state keeps no prompt either: briefs are hashes.
        let state = try String(decoding: Data(contentsOf: TaskObserver.stateURL(home: h.home)), as: UTF8.self)
        #expect(!state.contains("SECRET") && !state.contains("payment"))
    }

    @Test func fingerprintsMatchAcrossTheT3Preamble() {
        let brief = try! #require(Fingerprint.brief(Self.brief))
        #expect(Fingerprint.candidates("Act as the review sub-agent for this task.\n\n" + Self.brief).contains(brief))
        #expect(Fingerprint.candidates(Self.brief).contains(brief))
        #expect(!Fingerprint.candidates("Something else entirely, not the brief at all, really not.").contains(brief))
        #expect(Fingerprint.brief("too short") == nil)
    }
}
