import Foundation
import Testing
@testable import HeadroomKit

/// The run lifecycle: a turn that ended is the person's move; a session that ended (or went quiet for good) settles the run as
/// left; resuming reopens it. Work only a person can do is theirs, and a session can do several jobs.
@Suite struct TaskLifecycleTests {
    /// After a plan of two tasks, one done, worked on for 20 minutes, the turn ended.
    @Test(arguments: Scenario.all("""
    a turn that ended is your turn, not left
        1201+8m?        run stopped your_turn !left !settled attention=planned
        1201+8m?        run turn_ended_at=1201 turn_seconds=1200    # the turn's own work, from its first sign of life to when it ended

    twelve hours after the turn ended it is left
        1201+11h?       run !left
        1201+12h+60?    run stopped left settled !your_turn attention=done      # still `stopped` on disk: an older reader never reads it as running

    a session that ends settles the run, and resuming reopens it
        1300            end
        1310?           run stopped left turn_seconds=nil
        1400            resume
        1410?           run !left !settled

    the orchestrator working again reopens a run whose session ended
        1300            end
        1500            session to=1560
        1570?           run running !left
    """, opening: """
        0       add a b; session to=20m; start a
        19m     done a
        1201    stop
    """)) func turns(_ s: Scenario) { s.play() }

    @Test(arguments: Scenario.all("""
    a session gone silent with nothing active is left
        0       add a b; session to=600; start a        # killed: no stop, no end
        600+1h? run !left
        660+2h? run stopped left

    a run paused at a limit is never left, until its session ends
        0       add a; start a; session to=300
        310     wait a for=limit
        310+5h? run waiting wait_reason=limit !left
        400     end
        500?    run stopped left

    work that is yours is never a question
        0       add build submit; session to=600; start build
        500     done build
        510     wait submit for=you "Submit it in App Store Connect"
        560?    run running !needs_input question=nil
        560?    submit waiting wait_reason=you attention=planned progress=0,0,0
        601     stop                                    # only yours left: your turn, never stuck
        700?    run your_turn !stale wait_reason=nil
        800     end
        810?    run left

    a new plan after the last one finished is a new job, and the run is about it
        0       meta "Port the API"; add api "Port the API"; add tests "Tests"; session to=900 rate=10; start api
        800     done api
        850     done tests
        901     stop
        2000    session to=2600 rate=10                 # the person asks for something else: a new turn, then a new plan
        2010    add logo "Draw the logo"; add ship "Ship it"; start logo
        2610?   run running jobs=2 title="Draw the logo" done=0 job_nodes=logo,ship earlier_jobs=api,tests; api !counted; tests !counted
        2610?   run scope_changes=0 tokens=26000        # earlier work still counts in what the session spent
        2005    meta "Release with the new logo"
        2610?   run title="Release with the new logo"

    a new group after the last plan finished is a new job
        0       add api "Port the API"; session to=900; start api
        800     done api
        901     stop
        2000    session to=2600
        2010    add ship/tag "Tag the release"; add ship/notes "Write the notes"
        2610?   run jobs=2 title="Tag the release" job_nodes=ship,ship/tag,ship/notes earlier_jobs=api

    a task added under a group that is already there is more of the same job
        0       add api/a; session to=900; start api/a
        800     done api/a
        901     stop
        2000    session to=2600
        2010    add api/b
        2610?   run jobs=nil

    a pivot within a turn stays one job
        0       add a; session to=300
        100     fail a "doing it another way instead"
        110     add b
        200?    run jobs=nil

    a journal with no turns at all is one job
        0       add a
        10      done a
        1h      add b
        3700?   run jobs=nil nodes.id=a,b
    """)) func settlingAndJobs(_ s: Scenario) { s.play() }

    /// An orchestrator with agents a and b, and c spawned by a; nothing declared.
    @Test(arguments: Scenario.all("""
    agents count as the plan
        10?     run running !has_declared_tasks done=0
        10?     run nodes.id=~agent-a,~agent-c,~agent-b nodes.parent=nil,~agent-a,nil      # the session is no task
        20      finished agent:b
        21      finished agent:c
        # Finished agents over spawned agents: b and c of a, b, c. a weighs its own unit and c's.
        30?     run running estimate=\(2.0 / 3) nodes.share=\(2.0 / 3),\(1.0 / 3),\(1.0 / 3); ~agent-a running estimate=0.5 effort=8
        30?     run done=0                              # agents ending on their own are a guess, not a confirmed outcome
        40      finished agent:a
        50?     run running estimate=0.99               # but the orchestrator's turn hasn't ended
        45      stop
        50?     run done progress=1,1,0 nodes.counted=1,1,1

    a run with no plan isn't done between batches
        20      finished agent:c
        21      finished agent:a
        22      finished agent:b
        23      session to=300
        300?    run running                             # not done, so no "finished" alert, and the next batch carries on the same run
        310     spawn agent:d parent=session:1
        320?    run running
        350     stop                                    # from before the last agent ended: doesn't finish it either
        400     finished agent:d
        409?    run running
        410     stop
        420?    run done

    a session that ended for good finishes a run with no plan
        20      finished agent:c
        21      finished agent:a
        22      finished agent:b
        30      end
        40?     run done

    a failed agent makes the run partial
        20      finished agent:c
        21      finished agent:a
        22      crashed agent:b
        23      stop
        30?     run partial; ~agent-b failed

    declaring late keeps earlier agents counting
        3       spawn agent:d parent=session:1
        4       finished agent:b agent:c agent:a
        6?      run estimate=0.75
        5       add api
        20      spawn agent:late parent=session:1       # after the plan: a helper
        25      finished agent:late
        # Four agents (16) beside one task (4): three quarters of 16 of 20.
        30?     run has_declared_tasks !mirrored estimate=0.6 nodes.id=~earlier,~agent-a,~agent-c,~agent-b,~agent-d,api,~agent-late
        # The counted leaves, plus a's own unit beside the agent it spawned, make the whole.
        30?     run nodes.share=0.8,0.4,0.2,0.2,0.2,0.2,0
        30?     ~earlier title="Earlier work"; ~agent-b parent=~earlier counted; api counted; ~agent-late !counted

    observed waits don't declare
        5       wait attempt=agent:b for=input src=harness
        6?      run !has_declared_tasks; ~agent-b waiting wait_reason=input !declared

    an observed wait naming the orchestrator is the run's own
        5       wait attempt=session:1 for=input src=harness
        6?      run needs_input

    session activity keeps the run fresh and counts tokens
        900     activity session:1 tokens=500
        1000?   with stale=300; run !stale tokens=500

    a later label names the agent's task
        1       spawn agent:x agent_type=Explore src=hook
        2?      ~agent-x title=Explore
        3       spawn agent:x parent=session:1 "Survey the API"
        4?      ~agent-x title="Survey the API"
    """, opening: """
        0       spawn session:1 kind=session
        1       spawn agent:a parent=session:1
        2       spawn agent:b parent=session:1
        3       spawn agent:c parent=agent:a
    """)) func undeclaredRuns(_ s: Scenario) { s.play() }
}
