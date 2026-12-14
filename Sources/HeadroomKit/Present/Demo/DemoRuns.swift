import Foundation

/// Agent-run fixtures for the Runs tab, the menu bar indicator, Activity's recent runs and
/// Settings (`--render runs`). Every title is an invented, generic example.
extension Demo {
    public struct RunScenario {
        public var name: String
        public var runs: [TaskRun]
        /// Runs the user's other Macs synced, listed with this Mac's.
        public var remote: [RunDigest] = []
        public var expanded: Set<String> = []
        /// Rows shown opened (`RunsPresenter.rowKey`).
        public var opened: Set<String> = []
        public var allRecent: Bool = false
    }

    public static func runScenarios(now: Date) -> [RunScenario] {
        let declared = declaredRun(now: now), finished = finishedRun(now: now), mixed = mixedRuns(now: now)
        func one(_ name: String, _ run: TaskRun, opened rows: String...) -> RunScenario {
            RunScenario(name: name, runs: [run], opened: Set(rows.map { RunsPresenter.rowKey(run: run.id, row: $0) }))
        }
        var expanded = one("declared-expanded", declared, opened: "schema", "tests") // The same run with its finished rows shown and two rows opened
        expanded.expanded = [declared.id]
        return [
            one("declared", declared), // A declared plan in progress: the percent, its counts and the task map
            expanded,
            one("observed", observedRun(now: now)), // Nothing declared: the agents Headroom saw spawned
            one("input", inputRun(now: now), opened: "inventory"), // An agent is asking a question, with answers offered
            one("timeline", timelineRun(now: now)), // Forecast to hit the 5-hour window before it finishes
            one("limit", limitRun(now: now)), // Waiting on the 5-hour limit, with the warning
            one("mirrored", mirroredRun(now: now)), // A plan read from the session's own todo list
            RunScenario(name: "your-turn", runs: [yourTurnRun(now: now), finished]), // The agent ended its turn with work open, one task yours
            one("left", leftRun(now: now)), // The session ended at 95% with the must-haves done: settled, with a receipt
            one("finished", finished, opened: "bench"), // Done, with a failed optional task: the receipt
            one("failed", failedRun(now: now)), // A critical task failed
            one("replaced", replacedRun(now: now), opened: "root"), // Done: a failed approach was worked around another way
            one("closed", abandonedRun(now: now)), // Closed from the card
            one("large", largeRun(now: now)), // A session that ran for days: 1,004 agents
            RunScenario(name: "mixed", runs: mixed), // Live runs, then the last day's settled ones
            RunScenario(name: "mixed-all", runs: mixed, allRecent: true), // Every settled run of the last day listed
            RunScenario(name: "working", runs: [declared, observedRun(now: now), quietRun(now: now), finished]), // The lead one opened in place
            RunScenario(name: "limit-lead", runs: [limitRun(now: now), timelineRun(now: now), finished]), // The lead run paused at the 5-hour limit
            RunScenario(name: "settled", runs: settledRuns(now: now)), // Nothing running: the day's receipt, then the runs by day
            RunScenario(name: "other-macs", runs: [declared, finished], remote: otherMacRuns(now: now)), // With the other Macs' runs
            RunScenario(name: "empty", runs: []), // Nothing tracked yet
        ]
    }

    /// What two other Macs synced: the Mac Studio shares task names and questions, the MacBook Air
    /// only structure, and it went quiet an hour and a half ago.
    public static func otherMacRuns(now: Date) -> [RunDigest] {
        func studio(_ r: TaskRun) -> RunDigest { synced(r, mac: "Mac Studio", device: "studio", names: true, now: now) }
        return [studio(inputRun(now: now)), studio(observedRun(now: now)),
                synced(mirroredRun(now: now), mac: "MacBook Air", device: "air", names: false, lastSeen: now.addingTimeInterval(-95 * 60), now: now),
                studio(failedRun(now: now))]
    }

    /// `r` as another Mac would have synced it: names, rows and the question only with `names`,
    /// and `lastSeen` when that Mac has gone quiet with the run still live.
    public static func synced(_ r: TaskRun, mac: String, device: String, names: Bool, lastSeen: Date? = nil, now: Date) -> RunDigest {
        var d = RunsPresenter(now: now).digest(r, id: device + ":" + r.id, names: names, question: names)
        (d.mac, d.lastSeen) = (mac, r.state.isTerminal ? nil : lastSeen)
        // As a Mac from before the task map and the asker synced it.
        d.segments = []
        d.question?.asker = nil
        return d
    }

    /// Several live runs (one asking, one your turn, one quiet) and settled ones: done, left,
    /// closed, failed last night, and two short sessions.
    public static func mixedRuns(now: Date) -> [TaskRun] {
        ([inputRun, yourTurnRun, declaredRun, observedRun, quietRun, finishedRun, leftRun, failedRun, abandonedRun, mirroredFinishedRun,
          shortRun].map { $0(now) }
            + shortSessions(now: now)).sortedForDisplay()
    }

    /// A day with nothing running: the runs that settled today and last night.
    public static func settledRuns(now: Date) -> [TaskRun] {
        ([finishedRun, leftRun, replacedRun, abandonedRun, mirroredFinishedRun, shortRun, failedRun].map { $0(now) }
         + shortSessions(now: now)).sortedForDisplay()
    }

    /// Menu bar states: three runs going, two asking, the lead run gone quiet.
    public static func menuBarRunSets(now: Date) -> [(String, [TaskRun])] {
        let declared = declaredRun(now: now), observed = observedRun(now: now), input = inputRun(now: now)
        var second = input
        (second.id, second.title) = ("demo-input-2", "Rename the billing tables")
        return [("one", [declared]), ("observed", [observed]), ("several", [declared, observed, mirroredRun(now: now)].sortedForDisplay()),
                ("input", [input, declared].sortedForDisplay()), ("two-input", [input, second, declared].sortedForDisplay()),
                ("quiet", [quietRun(now: now)])]
    }

    /// Writes fixtures in minutes: every time is minutes before `now`, every length in minutes.
    private struct Script {
        var now: Date
        static let iTerm = "com.googlecode.iterm2"

        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

        /// A task under the one its id names ("api/routes"), worked on from `from` until `to`.
        /// `done` is how much of it is finished, when some is, and `estimate` how far along it looks.
        func task(_ id: String, _ title: String, _ state: TaskState, _ from: Double? = nil, _ to: Double? = nil, _ tokens: Int64 = 0,
                  done: Double = 0, estimate: Double? = nil, importance: TaskImportance = .normal, steps: TaskSteps? = nil, note: String? = nil,
                  waits: TaskWaitReason? = nil, waitNote: String? = nil, failure: String? = nil, evidence: String? = nil, confirmed: Bool = true,
                  active: Int = 0, agents: Int? = nil, retries: Int = 0, stale: Bool = false, last: Double? = nil, share: Double = 0,
                  worked: Double = 0) -> TaskNode {
            let path = id.split(separator: "/"), moving = state == .running || (state == .waiting && waits != .you)
            let progress = state == .done ? .complete : TaskProgress(done: done, inFlight: moving ? ((1 - done) * 100).rounded() / 100 : 0,
                                                                     estimate: estimate ?? (moving ? 0.3 : 0))
            return TaskNode(id: id, title: title, parent: path.count > 1 ? path.dropLast().joined(separator: "/") : nil, depth: path.count - 1,
                            state: state, waitReason: waits, stale: stale, progress: progress, importance: importance, confirmed: confirmed,
                            counted: !(importance == .optional && state == .failed) && state != .skipped && state != .cancelled, steps: steps,
                            note: note, waitNote: waitNote, evidence: evidence, failure: failure,
                            attempts: TaskAttemptsSummary(count: agents ?? active, active: active, retries: retries), tokens: tokens,
                            startedAt: from.map(ago), endedAt: to.map(ago), lastActivityAt: (last ?? to ?? from).map(ago), share: share,
                            workingSeconds: worked * 60)
        }

        /// A run from `from` to `to`, by default a finished one with a declared plan. `progress` is
        /// done, in flight and the estimate; `model` did all of it; `host` also sets its folder and repo.
        func run(_ id: String, _ title: String, _ project: String, _ from: Double, _ to: Double, _ tokens: Int64,
                 _ state: TaskRunState = .done, _ progress: (Double, Double, Double) = (1, 0, 1), harness: String = "claude-code",
                 model: String? = nil, host: String? = nil,
                 worked: Double, asked: Double = 0, limited: Double = 0, idle: Double = 0, declared: Bool = true, mirrored: Bool = false,
                 _ nodes: [TaskNode]) -> TaskRun {
            let parents = Set(nodes.compactMap(\.parent))
            let nodes = nodes.map { n in
                var n = n
                n.leaf = !parents.contains(n.id)
                n.declared = n.declared && declared && !mirrored; n.confirmed = n.confirmed && declared
                return n
            }
            return TaskRun(id: id, title: title, project: project, harness: harness, startedAt: ago(from), updatedAt: ago(to), state: state,
                           progress: TaskProgress(done: progress.0, inFlight: progress.1, estimate: progress.2), tokens: tokens,
                           hasDeclaredTasks: declared, nodes: nodes,
                           time: TaskTimeSplit(working: worked * 60, waitingInput: asked * 60, waitingLimit: limited * 60, idle: idle * 60),
                           tokensByModel: model.map { [$0: tokens] } ?? [:], mirrored: mirrored, host: host,
                           cwd: host.map { _ in "/Users/demo/src/" + project }, repo: host.map { _ in "acme/" + project })
        }
    }

    /// "Move checkout to the new payments API": a plan with a three-level tree, a bit over half done.
    public static func declaredRun(now: Date) -> TaskRun {
        let s = Script(now: now), w = 42.0
        var r = s.run("demo-declared", "Move checkout to the new payments API", "storefront", 72, 1, 2_310_000, .running, (0.62, 0.24, 0.62),
                      host: Script.iTerm, worked: 66, asked: 4, idle: 2, [
            s.task("schema", "Migrate the orders schema", .done, 70, 52, 412_000, importance: .critical,
                   evidence: "Migration 0042 applied on staging; row counts match", agents: 1, share: 8 / w, worked: 17),
            s.task("api", "Port the checkout endpoints", .running, 50, nil, 1_380_000, done: 0.55, estimate: 0.7),
            s.task("api/client", "Generate the payments client", .done, 50, 41, 240_000, share: 4 / w, worked: 9),
            s.task("api/routes", "Rewrite the routes", .running, 40, nil, 860_000, done: 0.4, estimate: 0.6),
            s.task("api/routes/cart", "Cart and totals", .done, 40, 22, 310_000, importance: .critical, share: 4 / w, worked: 18),
            s.task("api/routes/refunds", "Refunds", .running, 21, nil, 420_000, done: 0.25, estimate: 0.5, active: 2),
            s.task("api/routes/refunds/partial", "Partial refunds", .done, 21, 9, 120_000, share: 2 / w),
            s.task("api/routes/refunds/webhooks", "Refund webhooks", .running, 12, nil, 150_000, estimate: 0.33, share: 4 / w),
            s.task("api/routes/refunds/audit", "Audit log", .planned, share: 4 / w),
            s.task("api/routes/receipts", "Receipts", .running, 15, nil, 130_000, done: 0.5, estimate: 0.5, steps: TaskSteps(done: 2, total: 4),
                   note: "Templates ported, wiring the mailer", active: 1, share: 4 / w, worked: 14),
            s.task("api/auth", "Keep the old session tokens working", .done, 48, 30, 280_000, confirmed: false, share: 2 / w),
            s.task("tests", "Cover checkout end to end", .running, 18, nil, 390_000, done: 0.38, estimate: 0.38, importance: .critical,
                   steps: TaskSteps(done: 3, total: 8),
                   note: "41 of 58 passing; the refund cases wait on the webhooks", active: 1, agents: 2, retries: 1, share: 8 / w, worked: 16),
            s.task("docs", "Update the integration guide", .planned, importance: .optional, share: 2 / w),
        ])
        r.mustHaves = TaskMustHaves(done: 2, total: 3); r.etaSeconds = 26 * 60; r.branch = "payments-api"
        r.tokensByModel = ["claude-opus-5-5": 1_900_000, "claude-haiku-5-5": 410_000]
        return r
    }

    /// Nothing declared: nine agents a session spawned, one of which spawned two more.
    public static func observedRun(now: Date) -> TaskRun {
        let s = Script(now: now), id = "3f9b8c1e-6a0d-4c52-9e7a-1b2c3d4e5f60"
        var r = s.run(id, id, "design-system", 46, 2, 1_470_000, .running, (0.75, 0.25, 0.75), worked: 44, idle: 2, declared: false, [
            s.task("~agent-a1", "Survey the component library", .done, 44, 38, 210_000),
            s.task("~agent-a2", "Find every hard-coded colour", .running, 37, nil, 520_000, active: 1),
            s.task("~agent-a2/~agent-b1", "Scan the web package", .done, 35, 24, 140_000),
            s.task("~agent-a2/~agent-b2", "Scan the mobile package", .running, 34, nil, 160_000, active: 1),
            s.task("~agent-a3", "Draft the token names", .done, 30, 21, 90_000),
            s.task("~agent-a4", "Check contrast in dark mode", .done, 28, 16, 120_000),
            s.task("~agent-a5", "Check contrast in light mode", .done, 28, 15, 118_000),
            s.task("~agent-a6", "Write the migration notes", .done, 14, 6, 64_000),
            s.task("~agent-a7", "Review the token names", .done, 12, 3, 48_000),
        ])
        r.etaSeconds = 9 * 60; r.sessionTitle = "Audit the design tokens for contrast"
        r.cwd = "/Users/demo/src/design-system"; r.repo = "acme/design-system"
        return r
    }

    /// An agent asked a question and is waiting for the answer.
    public static func inputRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("0a7c4e2b-58d1-4f39-b6a2-9e1d7c3f5b80", "Database upgrade", "inventory-service", 41, 4, 406_000, .waiting, (0.40, 0.46, 0.40),
                      harness: "codex", model: "gpt-6-sol", host: "com.apple.Terminal", worked: 33, asked: 4, idle: 1, [
            s.task("inventory", "Take a snapshot", .done, 40, 29, 96_000, evidence: "Snapshot inv-2026-11-13 taken, restore tested on staging",
                   agents: 1, share: 4 / 14, worked: 11),
            s.task("migrate", "Switch the queries over", .waiting, 28, nil, 310_000, done: 0.2, estimate: 0.2, waits: .input,
                   waitNote: "May I drop the unused audit table?", active: 1, last: 4, share: 8 / 14, worked: 22),
            s.task("bench", "Compare query times", .planned, importance: .optional, share: 2 / 14),
        ])
        r.waitReason = .input
        r.question = TaskQuestion(text: "May I drop the unused audit table? Nothing has read it since March, and the new driver doesn't map its column types.",
                                  options: ["Drop it", "Keep it for now", "Rename it to audit_old"], task: "migrate", askedAt: s.ago(4))
        return r
    }

    /// Forecast to empty the 5-hour window an hour in, pause until it resets, then finish.
    public static func timelineRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = declaredRun(now: now)
        r.id = "demo-timeline"
        // Tokens suggest more than the closed tasks say; the forecast is a range until more close.
        r.progress = TaskProgress(done: 0.48, inFlight: 0.38, estimate: 0.62)
        (r.etaLowSeconds, r.etaHighSeconds) = (19 * 60, 34 * 60)
        r.limitOutlook = TaskLimitOutlook(provider: .claude, pauseAt: s.ago(-30), resumeAt: s.ago(-80), finishAt: s.ago(-105),
                                          tokensNeeded: 1_100_000, roomTokens: 600_000, share: 0.62)
        r.warning = "Claude 5-hour limit will likely run out first: around 2:10 PM, finish around 3:25 PM."
        return r
    }

    /// Blocked by the provider's 5-hour limit.
    public static func limitRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("demo-limit", "Clean up the contacts import", "crm-tools", 92, 12, 820_000, .waiting, (0.45, 0.3, 0.45), worked: 70,
                      limited: 12, [
            s.task("parse", "Parse the export files", .done, 90, 70, 180_000, share: 0.3),
            s.task("dedupe", "Merge duplicate contacts", .waiting, 68, nil, 640_000, estimate: 0.45, waits: .limit, active: 1, last: 12, share: 0.45),
            s.task("report", "Write the summary", .planned, share: 0.25),
        ])
        r.waitReason = .limit
        r.warning = "Claude 5-hour limit reached, back today 10:48 AM."
        // As the Mac's fold fills it while the provider is blocked: paused as of now, back when the window resets.
        r.limitOutlook = TaskLimitOutlook(provider: .claude, pauseAt: now, resumeAt: s.ago(-48), finishAt: s.ago(-82))
        return r
    }

    /// The plan comes from the session's own todo list, not from the agent.
    public static func mirroredRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        let titles = ["Read the failing test", "Find where the cache key is built", "Include the locale in the key", "Add a regression test",
                      "Run the whole suite", "Update the changelog", "Open the pull request"]
        var r = s.run("5c2e8a91-3b7d-4f60-a1c9-d84e6b2f0a17", "Fix the stale prices in the cart", "storefront", 31, 1, 640_000, .running,
                      (3.0 / 7, 1.0 / 7, 0.5), worked: 29, idle: 1, mirrored: true, titles.enumerated().map { i, title in
            s.task("plan-\(i)", title, i < 3 ? .done : i == 3 ? .running : .planned, i > 3 ? nil : 30 - Double(i) * 6,
                   i < 3 ? 26 - Double(i) * 6 : nil, share: 1.0 / 7)
        })
        r.etaSeconds = 14 * 60; r.cwd = "/Users/demo/src/storefront"
        return r
    }

    /// Running, but nothing has moved for a while.
    public static func quietRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("demo-quiet", "Reindex the help centre", "support-site", 42, 18, 220_000, .running, (0, 0.6, 0.24), harness: "codex",
                      worked: 22, idle: 18, [
            s.task("index", "Rebuild the search index", .running, 40, nil, 220_000, estimate: 0.4, active: 1, stale: true, last: 18, share: 0.6),
            s.task("verify", "Spot-check the results", .planned, share: 0.4),
        ])
        r.stale = true
        return r
    }

    /// The agent ended its turn with work open: one task left for it, and one only the user can do.
    public static func yourTurnRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("a41f6c2d-7e3b-4a90-8c15-2d6e9f0b7a33", "Tidy the settings module", "mobile-app", 72, 8, 235_000, .stopped, (0.5, 0, 0.5),
                      model: "claude-opus-5-5", host: Script.iTerm, worked: 58, idle: 6, [
            s.task("lint", "Fix the lint errors", .done, 70, 52, 75_000, share: 0.2, worked: 18),
            s.task("types", "Tighten the types", .done, 51, 18, 160_000, share: 0.3, worked: 30),
            s.task("split", "Split the settings screen", .planned, share: 0.35),
            s.task("review", "Approve the new settings layout", .waiting, waits: .you, waitNote: "Only you can sign off the design", share: 0.15),
        ])
        (r.turnEndedAt, r.turnSeconds) = (s.ago(8), 24 * 60)
        return r
    }

    /// The session ended at 95% with its must-haves done: one task cut short, and one that was
    /// the user's to do. Its third job this session.
    public static func leftRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        func past(_ id: String, _ title: String, _ n: Int, end: Double) -> [TaskNode] {
            ([(id, title, TaskFold.sessionID, 1)] + (1...n).map { ("\(id)/s\($0 - 1)", "Step \($0)", id, 2) }).map { task, title, parent, depth in
                var node = s.task(task, title, .done, end + 50, end)
                (node.parent, node.depth, node.counted) = (parent, depth, false)
                return node
            }
        }
        let session = TaskNode(id: TaskFold.sessionID, title: TaskFold.sessionTitle, state: .done, progress: .complete, declared: false,
                               counted: false)
        let earlier = past("limits", "Limits redesign and colour system", 7, end: 300) + past("protos", "Prototypes for the meter", 3, end: 230)
        var r = s.run("c7d2e9a0-4b16-4f3e-9a58-6e1f2b3c4d50", "Release 0.6.0 with the new logo", "agent-meter", 420, 95, 5_510_000, .stopped,
                      (0.75, 0, 0.95), model: "claude-opus-5-5", host: Script.iTerm, worked: 231, asked: 40, idle: 54, [session] + earlier + [
            s.task("logo", "Draw the new logo", .done, 220, 190, 410_000, importance: .critical, share: 0.2, worked: 28),
            s.task("merge", "Merge the redesign", .done, 188, 160, 300_000, importance: .critical, share: 0.25, worked: 24),
            s.task("release", "Release 0.6.0", .done, 158, 120, 520_000, importance: .critical, share: 0.3, worked: 36),
            s.task("tag", "Tag and ship to TestFlight", .parked, 118, nil, 112_000, estimate: 0.9, share: 0.15, worked: 12),
            s.task("submit", "Submit the iPhone app in App Store Connect", .waiting, waits: .you,
                   waitNote: "Only you can submit, so it never holds the run open", share: 0.1),
        ])
        r.mustHaves = TaskMustHaves(done: 3, total: 3); r.scopeChanges = 1; r.left = true; r.jobs = 3
        return r
    }

    /// Sessions that only kept a plan list for a few minutes, with no agents: folded into one line.
    public static func shortSessions(now: Date) -> [TaskRun] {
        let s = Script(now: now)
        let jobs = [("Rename a variable", 46.0, 4.0), ("Check the lint config", 130, 6), ("Fix a typo in the README", 360, 2)]
        return jobs.enumerated().map { i, job in
            let (title, end, long) = job
            return s.run("demo-short-session-\(i)", title, "scratch", end + long + 1, end, 12_000 + Int64(i) * 4_000, model: "claude-haiku-5-5",
                         worked: long, mirrored: true, [s.task("plan-0", title, .done, end + long, end)])
        }
    }

    /// Finished this morning; the optional benchmark failed.
    public static func finishedRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("demo-finished", "Speed up image uploads", "photo-site", 278, 176, 296_000, harness: "codex", model: "gpt-6-sol",
                      worked: 70, asked: 22, limited: 10, [
            s.task("upgrade", "Upgrade the image library", .done, 230, 205, 140_000, evidence: "libvips 8.17, all decoders pass", agents: 1),
            s.task("thumbs", "Regenerate the thumbnails", .done, 204, 188, 96_000, agents: 2, retries: 1),
            s.task("cdn", "Purge the CDN cache", .done, 187, 184, 22_000),
            s.task("resize", "Resize on upload", .done, 183, 178, 30_000),
            s.task("bench", "Benchmark decode times", .failed, 183, 176, 8_000, importance: .optional,
                   failure: "The benchmark host was unreachable (connection refused on port 9100), so no timings were taken", agents: 1, worked: 7),
        ])
        r.scopeChanges = 2
        return r
    }

    /// Finished last night: a critical task failed.
    public static func failedRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("demo-failed", "Ship the 2.3 release", "desktop-client", 702, 684, 101_000, .failed, (0.5, 0, 0.5), model: "claude-sonnet-5-5",
                      worked: 16, idle: 2, [
            s.task("build", "Build the release", .done, 700, 690, 60_000),
            s.task("sign", "Sign and notarize", .failed, 689, 684, 41_000, importance: .critical, failure: "The signing certificate has expired",
                   agents: 1, worked: 5),
            s.task("publish", "Publish the release notes", .cancelled, failure: "Nothing to publish without a signed build"),
        ])
        r.mustHaves = TaskMustHaves(done: 0, total: 1)
        return r
    }

    /// Finished: one approach failed and the agent took another way to the same end. Done, not
    /// "finished with failures".
    public static func replacedRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var root = s.task("root", "Root access + root perf tuning", .failed, 250, 248, 8_080,
                          failure: "Locked user build: OEM-signed OTA keys, AVB locked. Doing non-root shell-level tuning instead.", worked: 2)
        (root.replacedBy, root.counted) = ("tune", false)
        var r = s.run("demo-replaced", "Dor Box: auto-updater + max performance", "box-tools", 300, 244, 598_000, model: "claude-opus-5-5",
                      worked: 50, asked: 2, idle: 4, [
            s.task("app", "Build the launcher app", .done, 300, 270, 41_300, importance: .critical, evidence: "APK built and signed", agents: 1,
                   worked: 25),
            s.task("deploy", "Install and test on the box", .done, 268, 252, 44_000, importance: .critical,
                   evidence: "Silent update 1.11.2 → 1.12.1 verified", worked: 15),
            root,
            s.task("tune", "Non-root perf tuning", .done, 248, 244, 14_500, evidence: "14 apps disabled, animations 0.5×", worked: 4),
        ])
        r.mustHaves = TaskMustHaves(done: 2, total: 2); r.scopeChanges = 4
        return r
    }

    /// Closed from the card after it stopped half way.
    public static func abandonedRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        var r = s.run("demo-abandoned", "Retire the v1 router", "api-gateway", 301, 150, 228_000, .stopped, (0.33, 0, 0.33), model: "claude-opus-5-5",
                      worked: 98, idle: 52, [
            s.task("survey", "Survey the old endpoints", .done, 300, 280, 88_000),
            s.task("port", "Port them to the new router", .cancelled, 279, 200, 140_000, failure: "Closed"),
            s.task("delete", "Delete the old router", .cancelled, failure: "Closed"),
        ])
        r.abandoned = true
        return r
    }

    /// A short mirrored run that finished cleanly.
    public static func mirroredFinishedRun(now: Date) -> TaskRun {
        let s = Script(now: now), titles = ["Reproduce the crash", "Guard the empty list", "Add a test", "Run the suite"]
        return s.run("demo-mirrored-done", "Fix the empty-cart crash", "mobile-app", 412, 390, 84_000, harness: "codex", model: "gpt-6-sol",
                     worked: 22,
                     mirrored: true, titles.enumerated().map { i, t in s.task("plan-\(i)", t, .done, 410 - Double(i) * 5, 406 - Double(i) * 5) })
    }

    /// A quick one from early this morning.
    public static func shortRun(now: Date) -> TaskRun {
        let s = Script(now: now)
        return s.run("demo-short", "Weekly dependency bump", "photo-site", 601, 588, 41_000, model: "claude-haiku-5-5", worked: 13,
                     [s.task("bump", "Bump the dependencies", .done, 600, 592), s.task("test", "Run the tests", .done, 592, 588)])
    }

    /// Two weeks of receipts for Activity's "Recent runs".
    public static func recentRunRecords(now: Date) -> [RunRecord] {
        let older: [(String, Double, Double, TaskRunState, Int64)] = [
            ("Move search to the new index", 26, 95, .done, 1_240_000), ("Audit the billing exports", 50, 140, .partial, 610_000),
            ("Tidy the onboarding copy", 75, 25, .done, 90_000), ("Port the settings screen", 130, 210, .done, 2_050_000),
        ]
        let today = [finishedRun, leftRun, failedRun, abandonedRun, mirroredFinishedRun, shortRun].map { RunRecord($0(now)) }
        return today + older.enumerated().map { i, o in
            let end = now.addingTimeInterval(-o.1 * 3600)
            return RunRecord(id: "demo-old-\(i)", title: o.0, harness: "claude-code", startedAt: end.addingTimeInterval(-o.2 * 60), endedAt: end,
                             state: o.3, tokens: o.4, tokensByModel: ["claude-opus-5-5": o.4])
        }
    }

    /// A session that ran for four days: 1,004 agents (929 done, 24 failed, 51 running), mostly
    /// under a few long-lived coordinators, compacted the way the feed writer compacts it.
    public static func largeRun(now: Date) -> TaskRun {
        let s = Script(now: now), id = "8d2f4a6b-91c3-4e7d-a5b0-c4d3e2f1a0b9"
        var nodes: [TaskNode] = [], seed = 7, failed = 0
        func next(_ n: Int) -> Int { seed = (seed * 16807) % 2147483647; return seed % n }
        let subjects = ["Triage", "Reproduce", "Patch", "Review", "Test", "Document", "Benchmark", "Refactor"]
        let objects = ["the login flow", "the sync queue", "the image cache", "the billing export", "the search index",
                       "the settings page", "the upload retry", "the audit log", "the push service", "the report builder"]
        for c in 0..<4 {
            let coord = "~agent-c\(c)"
            nodes.append(s.task(coord, "Coordinate batch \(c + 1) of the backlog", .running, 5760 - Double(c) * 60, nil, 4_000_000, active: 1,
                                last: 1))
            for k in (c * 250)..<(c * 250 + 250) {
                let title = subjects[next(subjects.count)] + " " + objects[next(objects.count)]
                // The newest 47 still run (with the four coordinators, 51); 24 failed along the way.
                let state: TaskState = k >= 1000 - 47 ? .running : failed < 24 && k % 39 == 13 ? .failed : .done
                if state == .failed { failed += 1 }
                // Spread over four days, newest last.
                let start = 5700 - Double(k) * 5.6, running = state == .running
                nodes.append(s.task("\(coord)/~agent-\(k)", title, state, start, running ? nil : start - 4, Int64(40_000 + next(160_000)),
                                    failure: state == .failed ? "Exited with an error" : nil, active: running ? 1 : 0))
            }
        }
        var r = s.run(id, id, "support-backlog", 5762, 1, 118_400_000, .running, (0.93, 0.05, 0.94), worked: 4100, asked: 300, idle: 1300,
                      declared: false, nodes)
        r.sessionTitle = "Triage the support backlog"; r.repo = "acme/support"
        return TaskCompaction.compact(r, now: now)
    }
}
