import Foundation
import Testing
@testable import HeadroomKit

/// What the fold makes of a journal, rule by rule: `Scenario` explains the script.
@Suite struct TaskFoldTests {
    @Test(arguments: Scenario.all("""
    a path makes its groups
        0   add api/tests/unit "Unit tests"
        1?  run nodes.id=api,api/tests,api/tests/unit nodes.parent=nil,api,api/tests nodes.depth=0,1,2 nodes.declared=0,0,1
        1?  run nodes.title=api,tests,"Unit tests"

    planned, started and declared states
        0   add a b c d e f
        1   start b; done c "tests pass"; fail d "flaky"; skip e; cancel f
        2?  run nodes.state=planned,running,done,failed,skipped,cancelled
        2?  b started_at=1; c evidence="tests pass" confirmed ended_at=1; d failure=flaky

    an active attempt runs unless a later wait holds
        0   add a b
        1   wait a for=dependency "needs b"
        2   spawn agent:1 tag=a; spawn agent:2 tag=b
        3   wait b for=limit
        4?  a running; b waiting wait_reason=limit

    ended attempts give an unconfirmed outcome
        0   add ok bad retried
        1   spawn k1 tag=ok; spawn k2 tag=bad; spawn k3 tag=retried
        2   crashed k3
        3   spawn k4 tag=retried
        5   finished k1; crashed k2
        6   finished k4
        7?  ok done !confirmed ended_at=5; bad failed !confirmed; retried done count=2 retries=1

    a declared outcome wins and a new attempt reopens
        0   add a
        1   spawn k1 tag=a
        2   done a
        3?  a done                  # its attempt is still open
        4   spawn k2 tag=a
        5?  a running retries=1
        6   fail a "no"
        7   start a
        8?  a running retries=2

    an input wait clears on activity, others hold
        0   add a b
        1   spawn k1 tag=a; spawn k2 tag=b
        2   asks attempt=k1 "permission"; wait b for=dependency
        3?  a waiting wait_reason=input attention=needsInput
        4   activity k1 k2 tokens=100
        5?  a running; b waiting wait_reason=dependency

    stale is an overlay on running work, never on a group with active work
        0       add g/a g/b; spawn k1 tag=g/a; start g/b
        600     activity k1 tokens=10
        1200?   g/b running stale; g/a running !stale; g !stale; run !stale
        1200?   with stale=300; g stale; run stale attention=stale

    planned work never goes stale
        0       add x
        100000? x planned !stale
    """)) func leaves(_ s: Scenario) { s.play() }

    /// Cancelled = dropped when the plan changed: a must-have leaves the group short, other work is no failure.
    @Test(arguments: [
        "done p/a; start p/b": "running",
        "done p/a p/b": "done",
        "add p/a importance=critical; fail p/a; done p/b": "failed",
        "add p/a importance=critical; cancel p/a; done p/b": "partial",
        "fail p/a; done p/b": "partial",
        "cancel p/a; done p/b": "done",
        "add p/a importance=optional; fail p/a; done p/b": "done",
        "add p/a p/b importance=optional; cancel p/a; skip p/b; done p/c": "done",
        "skip p/a p/b": "skipped",
        "skip p/a; add p/b": "planned",
        "add p/a p/b": "planned",
        "add p/a; done p/b": "parked",
        "wait p/a for=limit; done p/b": "waiting wait_reason=limit",
    ]) func parentStatesDerive(children: String, state: String) { _ = TL("0 \(children)\n1? p \(state)") }

    @Test(arguments: Scenario.all("""
    the most urgent wait wins
        0   add p/a p/b p/c
        1   wait p/a for=dependency; wait p/b for=input; wait p/c for=limit
        2?  p wait_reason=input; run waiting wait_reason=input attention=needsInput

    a critical failure fails the run
        0   add api/a importance=critical; add api/b; add docs importance=optional; add api importance=critical
        1   fail api/a "broken"
        2   done api/b
        3   cancel docs
        4?  api failed; run failed attention=failed

    an outcome on a group closes what is open in it
        0   add g/a g/b
        1   done g/a
        2   skip g "not needed"
        3?  g/a done; g/b skipped; g done

    run states
        0   add a b
        1   start a
        2?  run running
        2   stop blocked=true       # an enforcing hook sent the agent back
        3?  run running
        2   stop
        3?  run stopped
        4   resume
        5?  run running
        6   spawn bg tag=b          # a background agent keeps the run running past the orchestrator's stop
        7   stop
        8?  run running
        9   finished bg
        10? run stopped
        11  asks "idle"
        12? run waiting wait_reason=input
        13  resume
        14  done a
        15? run done
        16  asks "idle"             # finished work ignores a later idle notification
        17? run done

    the orchestrator working again clears a stop, an agent's report doesn't
        0   add a
        1   start a
        2   stop
        3   progress a step=1 steps=3
        4?  run stopped
        4   session
        5?  run running

    a person's report clears a stop
        0   add a
        1   start a
        2   stop
        4   progress a step=2 src=user
        5?  run running
        5   end
        6?  run stopped

    a normal failure leaves the run partial
        0   add a b
        1   done a; fail b
        2?  run partial
    """)) func groupsAndRuns(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all("""
    a leaf's progress by its state
        0   add done planned failed cancelled frac bare wait; add steps steps=4
        1   done done; fail failed; cancel cancelled; start bare
        1   progress steps step=1 "one down"; progress frac fraction=0.3; progress wait fraction=0.5
        2   wait wait for=dependency
        3?  done progress=1,1,0; planned progress=0,0,0 counted; failed progress=0,0,0 counted; cancelled progress=0,0,0 !counted
        3?  steps done=0.25 in_flight=0.75 estimate=0.25 note="one down" steps=1,4; frac done=0.3 in_flight=0.7 estimate=0.3
        3?  bare done=0 in_flight=1 estimate=0; wait waiting done=0.5
        3?  run done=\(2.05 / 7)    # 7 equal leaves count (the cancelled one is set aside): 1 + 0.25 + 0.3 + 0.5 done

    steps override a fraction, and their total can arrive with the step
        0   add a
        1   progress a step=3 steps=5 fraction=0.9
        2?  a done=0.6

    tokens drive the estimate
        0   add a b effort=4
        1   spawn k1 tag=a; spawn k2 tag=b
        2   activity k1 tokens=2000; activity k2 tokens=1000000; progress b fraction=0.95
        3?  a estimate=0; run tokens=1002000                                # no calibration: the estimate is what's done
        3?  with tpu=1000; a estimate=0.5 done=0; b estimate=0.95           # 2000 / (1000 × 4); capped at 0.9, then never below done

    skipped and cancelled work, and an optional failure, leave the denominator
        0   add a b d e; add c importance=optional
        1   done a; skip b; fail c; cancel e
        2?  b !counted; c !counted; e !counted; run done=0.5

    effort weighs siblings and a parent keeps its own
        0   add big effort=8; add small effort=2; add big/x big/y effort=1
        1   done small big/x
        2?  big done=0.5 effort=8; run done=\((8 * 0.5 + 2 * 1) / 10)

    a running leaf with steps
        0   add p/a effort=4; add p/b
        1   progress p/a step=1 steps=2
        2?  p done=0.25

    the same work split into children
        0   add p/a effort=4; add p/b
        1   add p/a/1 p/a/2; done p/a/1
        2?  p done=0.25

    must-haves, and what changes the scope
        0   add a b c importance=critical; add d
        1   done a; skip c
        2   add a effort=8; add a effort=8; add e       # an effort changed after work began, the same again, a new task
        3?  run must_haves=1,2 scope_changes=2
    """)) func progress(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all("""
    a tagged attempt binds to its task
        0   add api/tests
        1   spawn agent:a1 agent_type=general-purpose model=claude-opus-5-5 provider=anthropic tag="Write the tests [hr:r1:api/tests]" "Write tests"
        2?  run nodes.id=api,api/tests; api/tests running count=1 active=1 last.model=claude-opus-5-5 last.agent_type=general-purpose

    untagged attempts are helpers, which never turn a declared task into a group
        0   add api
        1   spawn agent:lead tag=api
        2   spawn agent:helper parent=agent:lead "Explore the schema"
        3   spawn agent:stray "Look around"
        4?  run nodes.id=api,~agent-helper,~agent-stray; api leaf; ~agent-stray parent=nil !counted
        4?  ~agent-helper parent=api title="Explore the schema" !declared !counted

    with nothing declared the agents are the plan
        0   spawn agent:1 "one"; spawn agent:2 "two"
        5   finished agent:1
        6?  ~agent-1 done counted !confirmed
        6?  run running estimate=0.5 done=0     # an agent ending isn't a confirmed outcome

    a late tag moves the attempt
        0   add api/tests
        1   spawn agent:a1          # the hook sees the agent before the observer reads its prompt
        2?  run nodes.id=api,api/tests,~agent-a1
        2   spawn agent:a1 tag=[hr:r1:api/tests]
        3?  run nodes.id=api,api/tests; api/tests running count=1

    a parent key that arrives late places the implicit task
        0   add api; spawn lead tag=api
        1   spawn child
        2   spawn child parent=lead
        3?  ~child parent=api

    spawn cycles fall back to the root
        0   spawn x parent=y; spawn y parent=x
        1?  run nodes.parent=nil,nil

    a resumed agent reopens its task
        0   add a
        1   spawn k tag=a
        2   finished k
        3   done a
        4   spawn k tag=a
        5?  a running retries=1

    the session's end cuts open attempts short: quitting mid-task isn't finishing
        0   add a b
        1   spawn k1 tag=a; spawn k2 tag=b
        2   end
        3?  a parked active=0 last.outcome=interrupted !confirmed; b parked; run stopped done=0 estimate=0

    the session's end with no plan
        0   session
        1   spawn agent:1 agent:2 parent=session:1
        2   end
        3?  run stopped estimate=0

    an attempt that ended as interrupted
        0   add a
        1   spawn k tag=a
        2   finished k outcome=interrupted
        3?  a parked; run estimate=0
    """)) func attempts(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all("""
    the forecast comes from the recent rate of working time
        0       add a b c d; session to=1200
        600     done a
        900?    run eta_seconds=nil         # one leaf done
        1200    done b
        1200?   run eta_seconds=1200 eta_low_seconds=600 eta_high_seconds=2400
        4800?   run eta_seconds=1200        # an hour later it says the same
        3000    session to=5400             # half an hour idle, then c and d close and four tasks join
        3600    done c; add e f g h
        5400    done d
        5400?   run time.working=3600 time.idle=1800 time.waiting_input=0 time.waiting_limit=0 scope_changes=4
        # The last 45 minutes of working time saw b, c and d close (3 of 8): 0.375 per 2700 s, with half left.
        5400?   run eta_seconds=3600 eta_low_seconds=1800 eta_high_seconds=7200

    idle time doesn't slow the forecast
        0       add a b c d; session to=1800
        900     done a
        1800    done b
        5400    session to=6300             # an hour away, then 15 minutes more
        6300?   run eta_seconds=2700        # half done in 45 minutes of work, not the wall clock's 105
        6300    done c d
        6301?   run done eta_seconds=nil

    no forecast once stopped
        0       add a b c d; session to=1200
        600     done a
        1200    done b
        1201    stop
        1300?   run stopped eta_seconds=nil eta_low_seconds=nil eta_high_seconds=nil

    no forecast while waiting
        0       add a b c d; session to=1200
        600     done a
        1200    done b
        1201    asks "Which database?"
        1300?   run waiting eta_seconds=nil

    the range narrows as tasks close: 1.25 either way after ten
        0       add t0 t1 t2 t3 t4 t5 t6 t7 t8 t9 u0 u1 u2 u3 u4 u5 u6 u7 u8 u9; session to=6000
    \((0..<10).map { "    \($0 + 1)0m done t\($0)\n" }.joined())
        6000?   run eta_seconds=5400 eta_low_seconds=4320 eta_high_seconds=6750
    """)) func forecast(_ s: Scenario) { s.play() }

    @Test func scalingWeightsByAConstantChangesNothing() {
        let runs = [1, 7.5].map { scale in
            TL("""
            0   add a effort=\(scale); add b effort=\(3 * scale); add c effort=\(4 * scale); add c/x effort=\(2 * scale); add c/y effort=\(5 * scale)
            1   done a c/x; progress b fraction=0.4; spawn k tag=c/y
            2   activity k tokens=5000
            """).fold(3, ["tpu": 1_000 / scale])
        }
        for (x, y) in zip(runs[0].nodes.map(\.progress) + [runs[0].progress], runs[1].nodes.map(\.progress) + [runs[1].progress]) {
            #expect(abs(x.done - y.done) < 1e-9 && abs(x.inFlight - y.inFlight) < 1e-9 && abs(x.estimate - y.estimate) < 1e-9)
        }
    }

    /// Split a planned leaf into planned children: nothing above it moves.
    @Test func splittingALeafLeavesAncestorsAlone() {
        let whole = "0 add root/a effort=4; add root/b effort=2\n 1 done root/b\n"
        let x = TL(whole).fold(3), y = TL(whole + "2 add root/a/one effort=1; add root/a/two effort=9").fold(3)
        #expect(x.node("root").progress == y.node("root").progress && x.progress == y.progress && y.node("root/a").effort == 4)
    }

    @Test func tokensPerEffortUnitIsTheMedian() {
        // 1000, 3000, 10000 per unit: the median is 3000. The running leaf and the one with no tokens don't count.
        let tl = TL("""
        0   add t0 t3 effort=4; add t1 effort=2; add t2 open effort=1
        0   spawn k0 tag=t0; spawn k1 tag=t1; spawn k2 tag=t2; spawn k3 tag=t3; spawn ko tag=open
        1   activity k0 tokens=4000; activity k1 tokens=6000; activity k2 tokens=10000; activity k3 tokens=0; activity ko tokens=1000000
        2   finished k0 k1 k2 k3
        """)
        let other = TL("""
        0   add z effort=1 run=r2; spawn kz tag=z run=r2
        1   activity kz tokens=5000 run=r2
        2   done z run=r2
        """)
        func median(_ events: [TaskEvent]) -> Double? { TaskFold.tokensPerEffortUnit(TaskFold.fold(events, now: TL.t(3))) }
        #expect([tl.events, tl.events + other.events, []].map(median) == [3_000, 4_000, nil])
        #expect(TaskFold.foldCalibrated(tl.events, now: TL.t(3)).first?.node("open").progress.estimate == 0.9)
    }

    @Test func attentionOrder() {
        #expect(TaskAttention.allCases == [.needsInput, .failed, .stale, .limit, .running, .planned, .done])
        #expect(TaskAttention(state: .waiting, waitReason: .limit, stale: false) == .limit)
        #expect(TaskAttention(state: .parked, waitReason: nil, stale: false) == .planned)
    }
}

@Suite struct TaskIDTests {
    @Test(arguments: ["xs": 1, "XL": 16, "2.5": 2.5, "0": nil, "-1": nil, "huge": nil]) func effortsParse(_ text: String, _ effort: Double?) {
        #expect(TaskEffort.parse(text) == effort)
    }

    @Test func paths() {
        #expect(TaskPath.parent("api/tests/unit") == "api/tests" && TaskPath.parent("api") == nil)
        #expect(TaskPath.ancestors("api/tests/unit") == ["api", "api/tests"])
        let valid = ["api/tests", "phase-1.b/x_y", "~agent-a1"]
        #expect((valid + ["", "api//x", "a b", "a:b", "~"]).filter(TaskPath.isValid) == valid)
    }

    @Test func runIDsAreSanitized() {
        #expect(["abc-123_X.y", "a b/c:d", "", ".."].map(TaskRunID.sanitize) == ["abc-123_X.y", "a-b-c-d", nil, nil])
        #expect(TaskRunID.sanitize(String(repeating: "x", count: 100))?.count == 64)
        #expect(TaskPath.implicit(forAttempt: "agent:a49c") == "~agent-a49c")
    }

    @Test func tagsParse() {
        let ref = TaskRef(run: "7f3a", path: "api/tests")
        #expect(ref.tag == "[hr:7f3a:api/tests]")
        #expect(["7f3a:api/tests", "api/tests", "r:", "r r:x"].map { TaskRef($0) } == [ref, nil, nil, nil])
        let texts = ["Write tests [hr:bad] for it [hr:7f3a:api/tests] then [hr:other:x]", "no tag [hr:7f3a:", "[hr:a:b c]"]
        #expect(texts.map(TaskRef.firstTag) == [ref, nil, nil])
        #expect(["Fix it [hr:r1:api]", "r1:api/x", "api"].map { TaskEvent.AttemptSpec(key: "k", tag: $0).taggedPath } == ["api", "api/x", "api"])
    }
}
