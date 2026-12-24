import Foundation
import Testing
@testable import HeadroomCLI
@testable import HeadroomKit

/// `headroom task …` and `headroom tasks`, as typed. The wording of a mistake goes to standard error, so it is read off the same call to the MCP server.
@Suite(.serialized) struct TaskCLITests {
    static let opening = #"""
        $ task plan <<< {"title": "Refactor auth", "tasks": [{"id": "api", "title": "API", "children": [{"id": "schema", "title": "Schema"}, {"id": "tests", "title": "Tests", "steps": 4}]}, {"id": "docs", "title": "Docs"}]}
        """#

    @Test(arguments: Scenario.all(#"""
        the run is --run, then the id's RUN:, then HEADROOM_RUN, then the harness's session
            $ HEADROOM_RUN=a CLAUDE_CODE_SESSION_ID=b CODEX_THREAD_ID=c T3CODE_THREAD_ID=d task start t-a
            $ CLAUDE_CODE_SESSION_ID=b CODEX_THREAD_ID=c T3CODE_THREAD_ID=d task start t-b
            $ CODEX_THREAD_ID=c T3CODE_THREAD_ID=d task start t-c; T3CODE_THREAD_ID=d task start t-d
            a: has task.start task=t-a
            b: has task.start task=t-b
            c: has task.start task=t-c
            d: has task.start task=t-d
            64$ HEADROOM_RUN= task start x
            64$ HEADROOM_RUN=a task start pre:api/x     # `fix:auth` is a typo for `fix/auth`, not a new run
            pre: 0 events
            $ task start seed --run pre; HEADROOM_RUN=a task start a:own; HEADROOM_RUN=a task start pre:api/x
            pre: has task.start task=api/x
            $ HEADROOM_RUN=a task start pre:api/y --run flag
            flag: has task.start task=api/y
            pre: lacks task.start task=api/y
            $ task start x --run "my run/1"             # cut down to a safe file name
            my-run-1: has task.start task=x
        every single-task command
            $ task add api/tests --title "API tests" --effort l --importance critical --steps 5
            starts "[hr:r1:api/tests] added · run 0%"
            $ task add q --title Q --quiet
            = [hr:r1:q]
            $ task cancel q --quiet
            silent
            $ task add docs --title Docs --effort 1.5 --importance optional; task add a --title A; task add b --title B
            $ task start api/tests; task progress api/tests --step 2/5 --note "-- two down --"; task progress docs --fraction 0.25
            $ task wait docs --for dependency --note "after api"; task done a --evidence "it works"; task fail b --reason flaky
            $ task add c --title C; task skip c --reason "not needed"; task add d --title D; task cancel d
            r1? api/tests running title="API tests" effort=8 importance=critical steps=2,5 note="-- two down --"
            r1? docs waiting wait_reason=dependency wait_note="after api" effort=1.5; a evidence="it works"; b failure=flaky
            r1? c skipped note="not needed"; d cancelled; run project=nil harness=nil
            $ CLAUDE_CODE_SESSION_ID=s1 PWD=/Users/me/code/shop task start x        # the first event carries the run's metadata
            s1? run harness=claude-code project=shop
        mistakes in the arguments are usage errors, and write nothing
            64$ task add x; task add "x y" --title T; task add x --title "\n\t "; task add x --title T --effort huge
            64$ task add x --title T --importance vital; task add x --title T --steps 0; task note --title; task frobnicate
            64$ task progress x --step a/b; task progress x --fraction 1.5; task progress a b; task progress x --step 5/4; task progress x --step 3
            64$ task progress a --step 9223372036854775807/3        # at the edge of Int, where K + 1 would trap
            64$ task wait x; task wait x --for coffee; task fail x; task start; task done x --bogus; task status x; task plan x; task adopt
            64$ task start x --note n; task done x --reason r; task progress x --evidence e; task start x --force; task done x --quiet=yes
            r1: 0 events
            $ task add x --title --help                             # free text isn't a help flag
            $ task progress x "--note=half way" --fraction=0.5      # --flag=value works like --flag value
            r1? x note="half way" fraction=0.5
        the help and the guide
            $ task --help
            says "headroom task plan" "input|dependency|limit|you" "fail ID [ID …] --reason TEXT [--instead NEW] [--force]"
            $ task done -h
            says --force
            $ task wait --help
            says "--for you marks work only the user can do"
            $ task close --help
            says "usage: headroom task close"
            $ HEADROOM_RUN= task guide
            says "[hr:RUN:api/tests]"
            $ task guide                    # it opens by asking which you are, before anything about planning
            says "which are you" "Don't declare a plan" "r1 (from your environment" "under 3 steps" "headroom task plan" derived
            says "[hr:r1:api/tests]" "close the task yourself" "--for you" skip cancel "never started" "headroom task status"
        a plan declares a tree and prints its tags
            $ task plan <<< {"title": "Refactor", "project": "shop", "tasks": [{"id": "api", "title": "API", "effort": "l", "importance": "critical", "children": [{"id": "schema", "effort": 2}, {"id": "api/tests", "steps": 4}]}, {"id": "docs", "importance": "optional"}]}
            says "Declared 4 tasks in run r1" "  [hr:r1:api]  API\n    [hr:r1:api/schema]  schema\n    [hr:r1:api/tests]  tests\n  [hr:r1:docs]  docs"
            r1? run title=Refactor project=shop nodes.id=api,api/schema,api/tests,docs
            r1? api/schema effort=2; api/tests steps=0,4; docs importance=optional
            $ write ~/plan.json <<< [{"id": "x", "title": "X"}]
            $ task plan --run r2 --title Second --file ~/plan.json
            r2? run title=Second nodes.id=x
            $ task plan <<< {"project": "/Users/me/clients/shop", "tasks": [{"id": "api"}]}
            r1? run project=shop            # a path is stored as its folder's name
            $ cat ~/tasks/journal/r1.jsonl
            omits /Users/me
        a plan's mistakes, and what it doesn't know
            64$ task plan - <<< not json
            64$ task plan <<< {"tasks": []}
            64$ task plan <<< {"tasks": [{"title": "no id"}]}
            64$ task plan <<< [{"id": "a"}, {"id": "a"}]
            64$ task plan --file /nonexistent/plan.json
            1$ tool plan_tasks tasks=[{"id":"api","children":[{"id":"tests","effort":"huge"}]}]
            = plan: task api/tests: bad effort 'huge': use xs, s, m, l, xl or a positive number
            1$ tool plan_tasks tasks=[{"id":"a"},{"id":"b","children":[{"id":"c"}]},{"id":"b/c"}]
            says "b/c appears twice"
            r1: 0 events
            $ task plan <<< {"tasks": [{"id": "a", "name": "A", "subtasks": [{"id": "x"}]}], "owner": "me"}
            says "note: ignored \"owner\" in the plan\nnote: ignored \"name\" in task a (use \"title\")\nnote: ignored \"subtasks\" in task a (use \"children\")"
            $ task plan <<< [{"id": "z"}]
            says "already had a plan (a)" "headroom task cancel a"
        planning under an existing task keeps its title
            $ task plan <<< {"tasks": [{"id": "api", "title": "API changes", "children": [{"id": "schema", "title": "Schema"}]}]}
            $ task plan <<< {"tasks": [{"id": "api", "children": [{"id": "schema"}, {"id": "extra"}]}]}
            says "[hr:r1:api]  api" "[hr:r1:api/extra]  extra"
            r1? api title="API changes"; api/schema title=Schema; api/extra title=extra
            $ tool plan_tasks tasks=[{"id":"api","children":[{"id":"more"}]}]
            says "[hr:r1:api/more]  more"
            r1? api title="API changes"; api/more title=more
        before any plan, any id will do
            $ task start anything; task start else
            $ task status --run nobody
            says "nothing reported yet"
        agents' text is cleaned and capped
            $ task add a --title "Line one\nline two\u001b[31m red\u202e"; task fail a --reason "\u0007bell\tand tab"
            r1? a title="Line one line two[31m red" failure="bell and tab"
            $ harness task.progress task=b note="a\nb\u001bc"       # even what was written by hand, before cleaning, prints safely
            $ tasks
            says "a bc"
            omits "\u001b"
        closing a run
            $ task add a --title A; task add b --title B; task close --reason "not needed"
            says closed
            r1: has run.abandon reason="not needed"                 # still run.abandon on disk: older apps fold it
            r1? run abandoned settled
            64$ task close a; task close --run nobody
            $ task add a --title A --run old; task abandon --run old
            old? run abandoned
        work only the user can do
            $ task add a --title A; task add submit --title "Submit in App Store Connect"; task done a
            $ task wait submit --for you --note "only you can submit"
            says "submit is the user's to do"
            r1? submit wait_reason=you; run !needs_input question=nil
            64$ task wait submit --for later
            $ hook Stop; task status
            says "your turn" yours
            omits "stopped with work left"
        a run named by the session and its git details
            $ harness run.meta project=project-folder harness=codex session_title="Improve run titles" repo=ScaleXY/headroom branch=topic/titles
            $ harness attempt.upsert attempt=session:r1 kind=session
            $ task status
            says "run r1 \"Improve run titles\""
            $ tasks --run r1
            starts "● Improve run titles"
            says project-folder ScaleXY/headroom topic/titles
        agents that finished days ago are counted, not listed
            $ harness attempt.upsert attempt=session:1 kind=session
            $ harness attempt.upsert attempt=agent:o0 kind=agent parent=session:1 title="Old 0"; harness attempt.upsert attempt=agent:o1 kind=agent parent=session:1
            +1m
            $ harness attempt.end attempt=agent:o0 outcome=ok; harness attempt.end attempt=agent:o1 outcome=ok
            +2d
            $ harness attempt.upsert attempt=agent:new kind=agent parent=session:1 title="Still going"
            $ tasks
            says "Still going" "+ 2 finished earlier"
            omits "Old 0"
            $ tasks --json
            json runs.finished_earlier=2 runs.nodes.title="Still going"
        without the app, tasks shows a fold of what agents reported
            $ task plan <<< {"title": "Refactor auth", "tasks": [{"id": "api", "effort": "l", "children": [{"id": "schema", "title": "Schema", "importance": "critical"}, {"id": "tests", "title": "Tests", "steps": 4}]}, {"id": "docs", "title": "Docs", "importance": "optional"}]}
            $ task done api/schema; task progress api/tests --step 1; task fail docs --reason crashes; tasks
            says "● Refactor auth  " "must-haves 1/1" "✓ Schema" "● Tests" 1/4 "✗ Docs" crashes
            ends "(Headroom.app isn't running, so only tasks agents reported are shown)"
            omits "\u001b["
            $ tasks --json
            json schema=1 runs.id=r1 runs.nodes.id=api,api/schema,api/tests,docs runs.progress.done=0.625     # docs, optional and failed, doesn't count
            $ tasks --run nope
            says "No task runs in the last 7 days."
            64$ tasks --bogus; tasks --run ...          # an id that names nothing isn't every run
            $ tasks --run ""; tasks --run r1            # but none given is
            $ task done api/tests
            +1h
            $ tasks                                     # finished an hour ago: no longer active
            says "No active task runs."
            $ tasks --all
            says "✓ Refactor auth"
        """#))
    func commands(_ scenario: Scenario) { Home().play(scenario) }

    @Test(arguments: Scenario.all(#"""
        a typo never creates a task once a plan exists
            64$ task done api/shema; task start nothing-like-it
            r1: 5 events
            1$ tool update_task action=done id=api/shema
            says "no task api/shema in run r1. Did you mean api/schema?" "headroom task add api/shema"
            1$ tool update_task action=start id=zzzzzzzzzz      # far from everything: the open tasks instead
            says "Open tasks: api/schema, api/tests, docs"
            1$ tool update_task action=done id=fix:auth         # read as run `fix`, which doesn't exist
            says "no run 'fix'" fix/auth
            $ task add api/rate --title "Rate limits"; task start api/rate; task add docs --effort xs       # no title: it's known
            starts "[hr:r1:docs] updated · "
            r1? docs effort=1 title=Docs
        a failure worked around names what takes over
            64$ task fail api/schema --reason x --instead api/schema        # not itself
            $ task fail docs --reason "generator crashes" --instead docs-manual
            says "↷ docs failed, replaced by docs-manual" "headroom task add docs-manual"
            $ task add docs-manual --title "Write the docs by hand"
            r1? docs replaced_by=docs-manual !counted
            $ tasks
            says "↷ Docs" "replaced by docs-manual"
        a parent with open children closes only with --force
            $ task start api/schema
            64$ task done api
            1$ tool update_task action=done id=api
            says "api/schema (running), api/tests (planned)" --force
            r1? api/schema running
            $ task done api api/schema api/tests --evidence green       # with its children it may, and each keeps its own outcome
            r1? api/schema done evidence=green; api/tests done
            $ task add web --title Web; task add web/ui --title UI; task cancel web --force --reason replanned
            r1? web/ui cancelled
        several ids at once, in one run
            $ task start api/schema api/tests docs
            starts "started api/schema, api/tests, docs · run 0%"
            $ task skip api/tests docs --reason later
            starts "⊘ api/tests, docs skipped"
            r1? api/schema running; docs skipped note=later
            $ task start x --run r2
            1$ tool update_task action=done ids=["api/schema","r2:x"]
            says "one call reports on one run"
            64$ task progress api/schema docs
        steps must fit their total
            64$ task progress api/tests --step 5/4; task progress api/tests --step 5; task progress api/schema --step 2     # over, over the plan's 4, no total
            $ task progress api/schema --step 2/3; task progress api/schema --step 3
            r1? api/schema steps=3,3
        open tasks are named running first
            $ task start docs
            ends "open: docs (running <1m), api/schema (planned), api/tests (planned)"
        an agent that ended without a report leaves its task unconfirmed
            $ harness attempt.upsert attempt=agent:k tag=docs; harness attempt.end attempt=agent:k outcome=ok; tasks
            says "✓ Docs" unconfirmed
        every write answers in at most three lines
            $ task start api/schema
            = started api/schema · run 0% · open: api/schema (running <1m), api/tests (planned), docs (planned)
            +31m
            $ task progress api/tests --step 2/4                        # the task silent for over 20 minutes is named
            = api/tests 2/4 · run 16% · open: api/schema (running 31m), api/tests (running <1m), docs (planned)
            = api/schema has had no report for 31m: report its progress, or close it if it's finished.
            $ task done api/schema api/tests docs
            = ✓ api/schema, api/tests, docs done · run 100% · nothing open
        status is the caller's run, as a tree
            $ task progress api/tests --step 1/4 --note first; HEADROOM_RUN=elsewhere task add secret --title "Other project's notes"
            +22m
            $ task status
            = run r1 "Refactor auth" · 8% · 0 of 3 done
            = api       running  0/2
            =   schema  planned
            =   tests   running  1/4  22m, no report for 22m
            = docs      planned
            $ task status --titles
            says "tests   running  1/4  22m, no report for 22m  \"Tests\""
            $ task done api/schema api/tests; task status               # a finished group is one line
            ends "\napi   done     2/2\ndocs  planned"
            $ tasks --run r1
            says "Refactor auth"
            omits "Other project"
        adopting points a session at an earlier run
            64$ CLAUDE_CODE_SESSION_ID=new task adopt nope; HEADROOM_RUN= task adopt r1     # no such run, no session to link
            $ CLAUDE_CODE_SESSION_ID=new task adopt r1
            says "now reports into run r1" "run r1 \"Refactor auth\""
            $ CLAUDE_CODE_SESSION_ID=new task start api/schema
            r1? api/schema running
            $ hook SubagentStart session_id=new agent_id=z agent_type=Explore               # the new session's hooks follow it
            new: 0 events
            r1: last attempt.upsert attempt=agent:z kind=agent agent_type=Explore
            $ CLAUDE_CODE_SESSION_ID=new task adopt new; CLAUDE_CODE_SESSION_ID=new task start own      # its own id undoes it
            new: last task.start task=own
        """#, opening: opening))
    func reports(_ scenario: Scenario) { Home().play(scenario) }

    @Test func everyActionHasItsOwnHelp() {
        for action in TaskOps.actions + ["plan", "status", "adopt"] { Home("$ task \(action) --help\nsays \"usage: headroom task \(action)\"") }
    }

    @Test func aLongNoteIsCapped() {
        let h = Home("$ task progress a --note \(String(repeating: "x", count: 500))"), note = h.fold()?.node("a").note
        #expect(note?.count == TaskText.noteLimit && note?.hasSuffix("…") == true)
        #expect(TaskText.clean(String(repeating: "t", count: 200), limit: TaskText.titleLimit)?.count == 120)
    }

    /// A pipe nobody writes to, or a terminal: no hang, a usage error.
    @Test(arguments: [true, false]) func planNeverWaitsForInput(piped: Bool) {
        let silent = CLIInput(readAll: { Issue.record("read a silent pipe"); return Data() }, readLine: { nil }, isPiped: piped, isReady: { _ in !piped })
        let h = Home(), start = Date(), args = ["task", "plan"] + (piped ? [] : ["-"])
        #expect(HeadroomCLI.run(args, environment: ["HEADROOM_RUN": "r1"], output: { _ in }, home: h.url, input: silent, now: { h.now }) == 64)
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func theParserSaysWhyAPlanIsNotJSON() {
        #expect { try JSONSerialization.jsonObject(with: Data("{\"tasks\": [}".utf8)) } throws: { !TaskOps.jsonError($0).isEmpty }
    }

    @Test func theAppsTasksFileIsUsedWhileItRuns() throws {
        let h = Home(Self.opening) // run r1, written before the app's file: the app's copy wins
        func app(_ age: TimeInterval, pid: Int32 = getpid()) throws {
            let run = TaskRun(id: "r1", title: "From the app", project: nil, harness: nil, startedAt: h.now, updatedAt: h.now, state: .running, waitReason: nil,
                              stale: false, progress: .zero, mustHaves: TaskMustHaves(done: 0, total: 0), etaSeconds: nil, tokens: 0, scopeChanges: 0,
                              warning: "transcript unreadable", nodes: [])
            let feed = TasksFeed(generatedAt: Date().addingTimeInterval(-age), writerPID: pid, runs: [run])
            try TasksFile.encoder().encode(feed).write(to: TasksFile.url(home: h.url))
        }
        try app(-60)
        h.play("$ tasks\nsays \"From the app\" \"⚠ transcript unreadable\"\nomits \"isn't running\"")
        try app(60) // a run written to since is folded here, keeping the app's warning
        h.play("$ tasks\nsays \"Refactor auth\" \"⚠ transcript unreadable\"\n$ tasks --run r1\nsays \"Refactor auth\"")
        try app(-60, pid: 999_999) // a dead writer's file is ignored
        h.play("$ tasks\nsays \"Refactor auth\"")
        h.play("$ tasks --json")
        #expect(try TasksFile.decoder().decode(TasksFeed.self, from: Data(h.out.utf8)).run("r1")?.nodes.count == 4)
    }

    @Test func watchRedrawsOnChange() async {
        let h = Home(Self.opening + "\n$ task start api/tests"), lines = Lines()
        after(0.4) { _ = TaskCommand.run(["done", "api/tests"], ctx: h.ctx()) }
        let code = await offPool {
            let start = Date()
            var frames = 0
            // Other suites post the same notification, so draw until the change shows (or give up).
            return TasksCommand.run(["--watch"], ctx: h.ctx(out: lines.add, clock: Date.init)) { frame in
                frames += 1
                return !frame.contains("✓ Tests") && frames < 40 && Date().timeIntervalSince(start) < 10
            }
        }
        #expect(code == 0 && lines.all.count >= 2)
        #expect(lines.all.first?.contains("● Tests") == true && lines.all.last?.contains("✓ Tests") == true)
    }
}
