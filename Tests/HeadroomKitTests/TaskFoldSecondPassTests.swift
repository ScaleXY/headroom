import Foundation
import Testing
@testable import HeadroomKit

/// The second pass on the fold: a scenario per defect the reviews found, then the newer fields.
@Suite struct TaskFoldSecondPassTests {
    @Test(arguments: Scenario.all(#"""
    a run's wait for input clears on the orchestrator's next move
        0       add a; start a; add b; session to=60
        61      asks "Claude needs your permission to use Bash"
        70?     run waiting needs_input question.text="Claude needs your permission to use Bash" question.options= question.task=nil question.asked_at=61
        62      spawn agent:bg tag=b                        # a background agent working doesn't answer it
        90      activity agent:bg tokens=10
        100?    run needs_input
        120     session                                     # the person approved: the orchestrator moves again
        130?    run running question=nil !needs_input

    an agent's own question outlasts its own tool call
        0       add a; start a; session to=30
        31      wait for=input "Which database?\nPick one." options=["Postgres","SQLite",""]
        33      session                                     # the call's result and the reply asking it
        41      stop
        50?     run needs_input question.text="Which database? Pick one." question.options=Postgres,SQLite
        300     session                                     # answered: a new turn
        310?    run running question=nil

    a run's wait for a limit clears on later activity
        0       add a; start a; session
        10      wait attempt=session:1 for=limit src=hook
        20?     run waiting wait_reason=limit
        30      session
        40?     run running

    dead runs stop, and an agent silent that long is cut short
        0       add a b; session to=600
        10      spawn k tag=a
        600     activity k tokens=10                        # killed without hooks: nothing after this
        600+1h? run running stale
        7900?   run stopped !stale; a parked active=0 last.outcome=interrupted
        1300?   with abandon=600; run stopped
        660     session to=7900                             # the session goes on without it
        7900?   run running; a parked

    the session is the orchestrator, not an agent keeping the run alive
        0       session to=100; add a
        1       start a
        101     stop
        110?    run stopped

    a background agent's report after the stop doesn't undo it
        0       session; add a b
        1       start a
        5       spawn agent:bg tag=b
        11      stop
        12?     run running
        20      done b
        21      finished agent:bg
        30?     run stopped

    a run waiting on a person outlasts the silence
        0       add a; start a
        10      asks "?"
        3h+10?  run waiting

    a run waiting on a dependency doesn't
        0       add a; wait a for=dependency
        3h?     run stopped

    an optional group that fell short doesn't hold the run below 100%
        0       add core extras/x extras/y; add extras importance=optional
        1       done core extras/x; fail extras/y
        2?      extras partial !counted; run done progress=1,1,0

    everything skipped is done
        0       add a b
        1       skip a b
        2?      run done progress=1,1,0

    an unfinished run never reads 100%
        0       session
        1       spawn agent:1 parent=session:1
        2       finished agent:1
        3?      run running estimate=0.99
    """#)) func runState(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all(#"""
    a mistyped tag makes a helper, where the path still exists
        0       add api/tests api/schema
        1       spawn agent:x tag="Write them [hr:r1:api/test]"
        2?      run nodes.id=api,api/tests,api/schema,~agent-x nodes.counted=1,1,1,0 nodes.leaf=0,1,1,1 estimate=0
        2?      ~agent-x parent=api running; api/tests planned
        3       spawn agent:y tag=zzz/q                     # nothing of the path in the plan: at the top
        4?      ~agent-y parent=nil !counted
        5       spawn agent:z
        6       spawn agent:z tag=api/schemas               # a late mistyped tag places the helper the same way
        7?      ~agent-z parent=api
        8       spawn agent:w tag=[hr:r1:api/schema]        # a right tag still binds
        9?      api/schema count=1

    agents side by side aren't retries
        0       add a
        1       spawn k1 tag=a
        2       spawn k2 tag=a
        3       spawn k3 tag=a
        4?      a retries=0 count=3
        5       crashed k1 k2 k3
        6       spawn k4 tag=a
        7?      a retries=1

    a restart and the agent that picks it up are one retry
        0       add a
        1       start a
        2       spawn k1 tag=a
        5       crashed k1
        6       fail a "no"
        7       start a
        8?      a retries=1
        8       spawn k2 tag=a
        9?      a running retries=1
        10      crashed k2                                  # the agent after that one is a second, with or without a start
        11      spawn k3 tag=a
        12?     a retries=2
        13      finished k3                                 # reopened by an agent alone, after the orchestrator restarted and closed it itself
        14      fail a "still no"
        15      start a
        16      done a
        17      spawn k4 tag=a
        18?     a retries=4

    waits clear on later work
        0       add a b c; spawn kc tag=c
        1       wait a for=dependency "after b"; wait b for=limit; wait c for=dependency
        2?      a waiting; b waiting; c waiting
        3       progress a fraction=0.2; start b
        10      activity kc tokens=5                        # its own call to wait, showing up
        11?     a running; b running; c waiting
        120     activity kc tokens=9
        121?    c running

    agents' text is cleaned and cut
        0       meta "Run\ttitle\u202E"; add a "\#(String(repeating: "x", count: 300))"
        1       progress a "line one\nline two\u001B[31m red\u0007"
        2       fail a "\#(String(repeating: "y", count: 1000))"
        3       spawn agent:q "Look\r\naround"
        4?      a title=\#(String(repeating: "x", count: 119))… note="line one line two[31m red" failure=\#(String(repeating: "y", count: 399))…
        4?      run title="Run title"; ~agent-q title="Look  around"
    """#)) func binding(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all(#"""
    a step with no total isn't completion, and the latest report wins
        0       add a
        1       progress a step=3
        2?      a running steps=nil done=0; run estimate=0
        3       progress a steps=6
        4?      a steps=3,6 done=0.5
        5       progress a fraction=0.8
        6?      a done=0.8
        7       progress a step=4
        8?      a done=\#(4.0 / 6)

    groups weigh their children, unless an effort was declared
        0       add docs api/t0 api/t1 api/t2 api/t3 api/t4 api/t5 api/t6 api/t7 api/t8 api/t9
        1       done docs
        2?      api effort=40; run done=\#(1.0 / 11) nodes.share=\#([1.0, 10, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1].map { "\($0 / 11)" }.joined(separator: ","))
        0       add api effort=4
        2?      api effort=4; run done=0.5

    running tasks earn credit from time against finished ones
        0       add a b; spawn ka tag=a; spawn kb tag=b
        60      activity ka to=1200; activity kb to=600
        1200    done a "ok"                                 # 1200 s of work for effort 4: 300 s a unit
        1200?   a working_seconds=1200; b working_seconds=600 progress=0,0.5,1; run done=0.5 estimate=0.75
        660     activity kb to=2400
        2400?   b estimate=0.9                              # the guess stops short of done
        2400    progress b fraction=0.2
        2400?   b estimate=0.2                              # a report beats it

    the orchestrator's own tasks get its time and tokens
        0       add a effort=1; add b effort=3; add c; session base=1000    # context before any task started: nobody's
        10      start a b; spawn agent:c tag=c
        60      session to=1800 rate=10 base=1000
        # 18,000 tokens while a and b ran, split 1 : 3; c has an agent of its own. Alive while the orchestrator is: not quiet.
        1900?   with stale=300; a tokens=4500 working_seconds=1790 !stale; b tokens=13500; c tokens=0 stale; run tokens=19000
        1800    done a
        1900?   run tokens_per_effort=4500                  # a finished one feeds the calibration

    inferred outcomes are the estimate, not done
        0       add a b c; start c
        1       spawn k tag=a
        2       finished k; done b
        3?      a done !confirmed progress=0,1,1; run running done=\#(1.0 / 3) estimate=\#(2.0 / 3)
        3       done c "checked"                            # everything has an outcome: the run is done, and reads 100%
        4?      run done progress=1,1,0

    a huge effort gives no token forecast instead of trapping
        0       add big effort=1e15; add small
        10      start big
        60?     with tpu=100000; run running tokens_to_finish=nil; big effort=1e15      # past Int64

    an ordinary plan gets its figure
        0       add a effort=2
        10      start a
        60?     with tpu=100000; run tokens_to_finish=200000

    session tokens split across efforts that sum past a Double: what can't be split goes to the first task
        0       add a b effort=1e308
        10      start a b
        20      session to=200 rate=1000
        300?    run tokens=200000 nodes.tokens=200000,0
    """#)) func progress(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all(#"""
    time, tokens and where the run lives
        0       meta "T" harness=claude-code host=com.googlecode.iterm2 cwd=/Users/me/shop; meta    # nil leaves them
        0       add a; start a; spawn session:1 kind=session model=claude-opus-5-5; session to=600 rate=100
        100     spawn agent:x; activity agent:x tokens=500
        110     finished agent:x
        600     asks "Allow rm?"
        700?    run question.text="Allow rm?" question.task=nil question.asked_at=600 time.waiting_input=100
        900     session to=1500 rate=100                    # answered after five minutes
        1500?   run host=com.googlecode.iterm2 cwd=/Users/me/shop time.working=1200 time.waiting_input=300 time.waiting_limit=0 time.idle=0
        1500?   run tokens_by_model=150000,500 tokens_by_model.claude-opus-5-5=150000 tokens_by_model.unknown=500
        1500?   run recent_tokens_per_hour=451500 tokens_to_finish=nil      # no calibration, and no estimate to go on
        1500?   with tpu=50000; a estimate=0.75; run tokens_to_finish=50000
        1501    stop                                        # live only: a stopped run has no recent rate
        1600?   run recent_tokens_per_hour=nil time.working=1200 time.waiting_input=300 time.waiting_limit=0 time.idle=1

    a task's question carries its options
        0       add a
        1       spawn k tag=a
        2       wait a for=input "Drop the audit table?" options=["Drop it","Keep it"]
        3?      run question.text="Drop the audit table?" question.options="Drop it,Keep it" question.task=a question.asked_at=2
        3       progress a fraction=0.5
        4?      run question=nil

    a person hides a run, and gives up on it
        0       add a b c
        1       done a
        2       spawn k tag=b
        3       hide hidden=true
        4?      run hidden updated_at=2
        5       hide hidden=false
        6?      run !hidden
        7       abandon
        8?      run abandoned partial settled eta_seconds=nil nodes.state=done,cancelled,cancelled
        8?      c note=Abandoned; b active=0 last.outcome=interrupted

    giving up can say why
        0       add a
        1       abandon "Wrong approach"
        2?      a note="Wrong approach"

    a mirrored plan is the plan until one is declared
        0       session
        1       mirror 1=in_progress 2=pending 3=pending
        2?      run mirrored has_declared_tasks nodes.id=~plan/1,~plan/2,~plan/3
        2?      ~plan/1 running parent=nil title="Step 1" !declared
        2       spawn agent:h parent=session:1              # while one step is in progress: it helps with it
        3       mirror 1=completed 2=in_progress 4=pending
        4?      run nodes.id=~plan/1,~agent-h,~plan/2,~plan/4 done=\#(1.0 / 3)
        4?      ~agent-h parent=~plan/1 !counted; ~plan/1 done confirmed
        5       add api                                     # the mirror goes, and the agent seen before counts as earlier work
        6?      run !mirrored has_declared_tasks nodes.id=~earlier,~agent-h,api
        7       mirror 9=pending
        8?      run nodes.id=~earlier,~agent-h,api

    every step of a mirrored plan done: a step dropped from it isn't a failure
        0       session
        1       mirror 1=completed 2=cancelled
        2?      ~plan/2 cancelled; run done
        2       mirror 1=completed
        3?      run done nodes.id=~plan/1

    odd plan ids are made safe and kept apart
        0       mirror items=[{"id":"a b","title":"One","status":"pending"},{"id":"a:b","title":"Two","status":"pending"},{"id":"","title":"Three","status":"pending"}]
        1?      run nodes.id=~plan/a-b,~plan/a-b-2,~plan/item-3
    """#)) func runFields(_ s: Scenario) { s.play() }

    /// Outcomes an agent reported correctly must not read as failures: a failed approach another task took over from, a failure
    /// fixed later, work cancelled because the plan changed.
    @Test(arguments: Scenario.all(#"""
    a failure the agent worked around is not a failure
        0       add app importance=critical; add root effort=4
        1       done app "built"
        2       start root
        90      fail root "locked bootloader, no exploit. Doing non-root shell-level tuning instead."; add tune effort=4
        91      start tune
        300     done tune "14 apps disabled"
        400?    run done estimate=1
        400?    root failed replaced_by=tune !counted failure="locked bootloader, no exploit. Doing non-root shell-level tuning instead."

    without pivot words it is an ordinary failure, even with a task added right after
        0       add a
        1       fail a "timed out"
        2       add b
        3       done b
        10?     run partial

    a task added much later is not taken as the replacement
        0       add a
        1       fail a "no root; trying another way instead"
        600     add b
        601     done b
        700?    run partial

    an explicit instead links even without the words, and the replacement of a must-have is one
        0       add a importance=critical
        1       fail a "timed out" instead=b
        2       add b
        3?      b importance=critical; run running
        4       done b
        10?     run done must_haves=1,1

    if the replacement fails the original counts again
        0       add a importance=critical
        1       fail a "nope" instead=b; add b
        2       fail b "nope either"
        10?     run failed; a replaced_by=nil

    a failure fixed later is done and forgets why it failed
        0       add test
        1       fail test "5 tests timed out"
        5       start test
        9       done test "all pass"
        10?     run done; test done failure=nil retries=1

    cancelled work is a plan change, not a failure
        0       add a b
        1       done a
        2       cancel b "not needed after the redesign"
        10?     run done estimate=1

    a must-have dropped leaves the run short, though not failed
        0       add a; add b importance=critical
        1       done a
        2       cancel b
        10?     run partial

    an abandoned run is never done
        0       add a b
        1       done a
        2       abandon
        10?     run abandoned partial
    """#)) func replaced(_ s: Scenario) { s.play() }

    @Test(arguments: [
        "doing X instead": true, "a workaround": true, "will work around it": true, "worked around it": true, "using the fallback": true,
        "fall back to v1": true, "Falling back": true, "an alternative": true, "switching to npm": true, "switched to npm": true,
        "patched rather than rebuilt": true, "replaced by b": true, "replacing it": true, "a pivot": true, "timed out": false,
    ]) func aReasonThatNamesAnotherWay(_ reason: String, pivots: Bool) { #expect(TaskFold.pivots(reason) == pivots) }

    @Test(arguments: Scenario.all(#"""
    the session's own work is parked once it is gone
        0       add a; start a
        10      end
        20?     a parked in_flight=0

    a stopped turn's length is that turn's
        0       add a; start a; session to=600
        601     stop
        1000    session to=1300
        1301    stop
        1400?   run turn_ended_at=1301 turn_seconds=300

    a break past five minutes isn't work
        0       add a; start a; session
        5m      session
        10m+1   session
        10m+1?  run time.working=300 time.idle=301

    the recent rate leaves out what was spent before
        0       add a; start a; session to=3h rate=100
        3h?     run recent_tokens_per_hour=360000

    a replaced task started again is its own again
        0       add a b
        1       fail a "no" instead=b
        2?      a replaced_by=b
        3       start a
        4?      a running replaced_by=nil counted

    a must-have's named replacement is one, though it was there before
        0       add a importance=critical; add b
        1       fail a "no" instead=b
        2?      b importance=critical

    steps never read past their total
        0       add a b
        1       progress a step=5 steps=4; progress b step=4 steps=5
        2?      a steps=5,5; b steps=4,5
        3       add b steps=3
        4?      b steps=3,3

    a wait doesn't reopen finished work
        0       add a b
        1       done a
        2       wait a for=input "?"
        3?      a done wait_reason=nil

    a run given up on is taken up again
        0       add a b
        1       abandon
        2       resume
        3?      run !abandoned

    with two steps of a mirrored plan in progress a helper is under neither
        0       session
        1       mirror 1=in_progress 2=in_progress
        2       spawn agent:h parent=session:1
        3?      ~agent-h parent=nil

    the session's tokens aren't a delegated task's
        0       add a b; session
        1       spawn k tag=b
        2       start a b
        3       activity session:1 tokens=1000
        4?      a tokens=1000; b tokens=0
    """#)) func reports(_ s: Scenario) { s.play() }

    @Test func runsListNewestFirst() {
        let events = TL("0 add a run=old\n5 add a run=new\n5 add a run=other").events
        #expect(TaskFold.fold(events, now: TL.t(9)).map(\.id) == ["new", "other", "old"])
    }
}

@Suite struct TaskFoldPropertyTests {
    /// Random runs with every op: the run's numbers stay in range and agree with its state.
    @Test func randomRunsKeepTheirInvariants() {
        var rng = Seeded(seed: 7)
        func pick<T>(_ from: [T]) -> T { from.randomElement(using: &rng)! }
        for _ in 0..<350 {
            var tl = TL(pick(["0 spawn session:1 kind=session model=m", "0 add a"])), s = 0.0
            for n in 0..<Int.random(in: 5...70, using: &rng) {
                s += pick([5, 30, 120, 400, 3000])
                let id = pick(["a", "a/x", "a/y", "b", "b/z/q", "c", "c/z", "d"]), agent = "k\(Int.random(in: 0...n / 8, using: &rng))"
                let importance = pick(TaskImportance.allCases), reason = pick(TaskWaitReason.allCases), status = pick(TaskPlanItem.Status.allCases)
                let op = pick([
                    "add \(id) importance=\(importance) \(pick(["", "effort=1", "effort=8", "effort=0.5"])) \(pick(["", "steps=4"]))",
                    "start \(id)",
                    "progress \(id) \(pick(["", "step=0", "step=1", "step=6"])) \(pick(["", "steps=4"])) "
                        + "\(pick(["", "fraction=0.3", "fraction=-0.5", "fraction=1.5"])) \"n\"",
                    "wait \(pick(["", id])) for=\(reason) src=\(pick(["agent", "hook"])) \"q\"", "asks attempt=\(agent)",
                    "done \(id)", "fail \(id)", "skip \(id)", "cancel \(id)",
                    "spawn k\(n / 8) parent=\(pick(["session:1", agent])) \(pick(["", "tag=\(id)"]))",
                    "activity \(agent) tokens=\(Int.random(in: 0...200_000, using: &rng))", "activity \(agent) tokens=\(Int(s))",
                    "finished \(agent) outcome=\(pick(TaskAttemptOutcome.allCases))",
                    "stop", "resume", pick(["end", "", "", ""]), pick(["abandon", "", "", "", "", ""]), "hide hidden=\(pick([true, false]))",
                    "mirror 1=\(status.rawValue) 2=pending", "session rate=2", "session rate=2", "session rate=2",
                ])
                tl.play("\(s) \(op)")
            }
            for now in [s + 60, s + 4000, s + 9000] {
                for with in [[:], ["tpu": 5_000.0]] {
                    let r = tl.fold(now, with), leaves = r.nodes.filter { $0.leaf && $0.counted }
                    for p in r.nodes.map(\.progress) + [r.progress] {
                        #expect([p.done, p.inFlight, p.estimate].allSatisfy { (0...1).contains($0) })
                        #expect(p.done <= p.estimate + 1e-12 && p.done + p.inFlight <= 1 + 1e-12)
                    }
                    #expect(r.state.isTerminal ? r.state != .done || r.progress == .complete : r.progress.estimate < 1)
                    if let eta = r.etaSeconds {
                        #expect(r.state == .running && eta >= 0 && eta.isFinite)
                        #expect(r.etaLowSeconds! <= eta + 1e-9 && eta <= r.etaHighSeconds! + 1e-9)
                    }
                    #expect(r.question == nil || r.needsInput)
                    #expect([r.time.working, r.time.idle, r.time.waitingInput, r.time.waitingLimit].allSatisfy { $0 >= 0 })
                    let end = r.state.isTerminal || r.state == .stopped ? r.updatedAt : max(TL.t(now), r.updatedAt)
                    #expect(abs(r.time.total - end.timeIntervalSince(r.startedAt)) < 1e-6)
                    #expect(r.nodes.allSatisfy { $0.share >= 0 && ($0.counted || $0.share == 0) } && leaves.sum(\.share) <= 1 + 1e-9)
                    #expect(r.mustHaves.done <= r.mustHaves.total && leaves.sum(\.tokens) <= r.tokens)
                }
            }
        }
    }

    /// The fold recurses once per level of the tree, and the app folds off the main thread, where a stack is 512 KB. Nesting as deep
    /// as real plans and agent chains go has to fit with room to spare. Far deeper still overflows that stack (somewhere past 25
    /// levels in a debug build): nothing bounds the depth of a path or of a chain of spawns yet.
    @Test(arguments: [
        "0 start " + Array(repeating: "a", count: 12).joined(separator: "/"),
        "0 spawn k0\n" + (1..<12).map { "\($0) spawn k\($0) parent=k\($0 - 1)\n" }.joined(),
    ]) func twelveLevelsFoldOnASmallStack(script: String) {
        final class Box: @unchecked Sendable { var nodes = -1 }
        let box = Box(), done = DispatchSemaphore(value: 0), tl = TL(script)
        let t = Thread { box.nodes = tl.fold(60).nodes.count; done.signal() }
        t.stackSize = 512 * 1024
        t.start()
        done.wait()
        #expect(box.nodes == 12)
    }
}

/// Deterministic generator for the property tests.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 29)
    }
}
