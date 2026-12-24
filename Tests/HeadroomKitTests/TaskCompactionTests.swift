import Foundation
import Testing
@testable import HeadroomKit

/// Finished agents leave a run's list after a day, and observed files lose activity lines that change nothing.
@Suite struct TaskCompactionTests {
    static let now = Script.seconds("2d+60")!
    /// Three agents spawned two days ago (one of them spawning two more), one that failed, and one still running.
    static let longRun = TL("""
    0   spawn session:1 kind=session
    1   spawn agent:a parent=session:1
    2   spawn agent:b parent=session:1
    3   spawn agent:c parent=agent:a
    4   spawn agent:d parent=agent:a
    5   spawn agent:e parent=session:1
    10  finished agent:c
    11  finished agent:d
    12  finished agent:a
    13  crashed agent:e
    2d  spawn agent:f parent=session:1
    """).fold(now)
    static let compacted = TaskCompaction.compact(longRun, now: TL.t(now))

    /// a went with its two agents; the failed e stays; b (running) and f (new) stay.
    @Test func dropsOldFinishedLeavesDeepestFirst() {
        var rest = Self.longRun
        rest.nodes.removeAll { ["~agent-a", "~agent-c", "~agent-d"].contains($0.id) }
        rest.finishedEarlier = 3
        #expect(rest.nodes.map(\.id) == ["~agent-b", "~agent-e", "~agent-f"] && Self.compacted == rest)
        // Later, f has gone too, on top of the three.
        var later = rest
        later.nodes[2].state = .done
        TaskCompaction.compact(later, now: TL.t(Self.now + 2 * 86400)).check("run nodes.id=~agent-b,~agent-e finished_earlier=4")
        // Compacting again keeps the count, and within a day nothing goes.
        #expect(TaskCompaction.compact(rest, now: TL.t(Self.now)) == rest && TaskCompaction.compact(Self.longRun, now: TL.t(3600)) == Self.longRun)
    }

    @Test func aParentWithAnAgentLeftStays() {
        let run = TL("""
        1   spawn agent:a
        3   spawn agent:c parent=agent:a
        4   spawn agent:d parent=agent:a
        10  finished agent:c agent:d agent:a
        2d  spawn agent:g parent=agent:a
        """).fold(Self.now)
        TaskCompaction.compact(run, now: TL.t(Self.now)).check("run nodes.id=~agent-a,~agent-g finished_earlier=2")
        // Also where a itself says it is done.
        var closed = run
        closed.nodes[0].state = .done
        closed.nodes[0].endedAt = TL.t(10)
        TaskCompaction.compact(closed, now: TL.t(Self.now)).check("run nodes.id=~agent-a,~agent-g finished_earlier=2")
    }

    @Test func declaredRunsAreLeftAlone() {
        let run = TL("""
        0   add a
        1   done a
        2   add b
        """).fold(3 * 86400)
        #expect(TaskCompaction.compact(run, now: TL.t(3 * 86400)) == run)
    }

    @Test func theCountRoundTripsAndIsOptional() throws {
        var run = Self.compacted
        for count in [3, nil] {
            run.finishedEarlier = count
            let json = try TasksFile.encoder().encode(run)
            #expect(String(decoding: json, as: UTF8.self).contains("\"finished_earlier\"") == (count != nil))
            #expect(try TasksFile.decoder().decode(TaskRun.self, from: json) == run)
        }
    }

    @Test func agentTitleSkipsTheID() {
        let id = "3f9b8c1e-6a0d-4c52-9e7a-1b2c3d4e5f60"
        for (title, shown) in [(id, nil), ("  ", nil), ("8D2F4A6B-91C3-4E7D-A5B0-C4D3E2F1A0B9", nil), ("Fix the build", "Fix the build")] {
            #expect(TaskRun(id: id, title: title, startedAt: TL.t0, updatedAt: TL.t0, state: .running).agentTitle == shown)
        }
    }

    /// A long run the way the observer and an agent write it: the session and its agents report
    /// activity every 30 seconds, agents come and go, the agent declares and closes tasks, waits,
    /// stops and resumes, with idle stretches between.
    static func stream(seed: UInt64, hours: Double) -> (journal: TL, observed: TL) {
        var rng = Seeded(seed: seed), journal = TL(), observed = TL("0 spawn session:1 kind=session model=claude-opus-5-5 provider=claude")
        func pick<T>(_ from: [T]) -> T { from.randomElement(using: &rng)! }
        func chance(_ n: Int) -> Int { Int.random(in: 0..<n, using: &rng) }
        let ids = (0..<8).map { "t\($0)" } + ["g/a", "g/b"]
        for id in ids { journal.play("0 add \(id) effort=\(pick([1, 2, 4, 8])) importance=\(pick(TaskImportance.allCases))") }
        var tokens: [String: Int64] = ["session:1": 0], idleUntil = 0.0
        for t in stride(from: 30, through: hours * 3600, by: 30) {
            if t >= idleUntil, chance(200) == 0 { idleUntil = t + Double.random(in: 300...2400, using: &rng) }
            for key in tokens.keys.sorted() where key == "session:1" ? t >= idleUntil : chance(10) > 0 {
                tokens[key]! += Int64(chance(9000))
                observed.events.append(TaskEvent(at: TL.t(t), run: "r1", source: .harness, op: .activity(attempt: key, at: nil, tokens: tokens[key])))
            }
            let id = pick(ids)
            switch chance(120) {
            case 0, 1:
                let key = "agent:a\(Int(t))"
                tokens[key] = 0
                observed.play("\(t + 2) spawn \(key) parent=session:1 \(pick(["", "model=claude-sonnet-5-5"])) \(pick(["", "tag=[hr:r1:\(id)]"])) \"An agent\"")
            case 2:
                guard let key = tokens.keys.filter({ $0 != "session:1" }).sorted().randomElement(using: &rng) else { continue }
                tokens[key] = nil
                observed.play("\(t + 3) \(pick(["finished", "finished", "crashed"])) \(key)")
            case 3...10:
                journal.play("\(t + 4) " + pick([
                    "start \(id)", "progress \(id) step=\(chance(5)) \(pick(["", "steps=4"])) \"on it\"", "done \(id) \"ok\"", "fail \(id) \"broke\"",
                    "wait \(pick(["", id])) for=\(pick(TaskWaitReason.allCases)) \"?\"", "asks \"permission\"", "stop", "resume",
                ]))
            default: break
            }
        }
        return (journal, observed)
    }

    /// What a run's events fold to, some times after its last.
    func folds(_ events: [TaskEvent]) -> [TaskRun] {
        let last = events.map(\.at).max()!.timeIntervalSince(TL.t0)
        return [0, 600, 3 * 3600].flatMap { [TL(events).fold(last + $0), TL(events).fold(last + $0, ["tpu": 20_000])] }
    }

    @Test func droppingTheActivityChangesNoFold() {
        var dropped = 0
        for seed in 1...6 as ClosedRange<UInt64> {
            let (journal, observed) = Self.stream(seed: seed, hours: 12), all = journal.events + observed.events
            let drop = TaskCompaction.droppableActivity(journal: journal.events, observed: observed.events)
            dropped += drop.count
            let kept = observed.events.indices.filter { !drop.contains($0) }.map { observed.events[$0] }
            #expect(folds(all) == folds(journal.events + kept), "seed \(seed)")
            // Only activity goes, and none from the last hours.
            let recent = all.map(\.at).max()!.addingTimeInterval(-TaskFold.recentLookback)
            #expect(drop.allSatisfy { observed.events[$0].op.name == "attempt.activity" && observed.events[$0].at < recent }, "seed \(seed)")
        }
        #expect(dropped > 1000)
    }

    @Test func appendingCompactsTheObservedFile() throws {
        let home = Home(), (journal, observed) = Self.stream(seed: 42, hours: 16), count = observed.events.count
        try home.append(journal)
        // In batches, as the observer writes.
        for i in stride(from: 0, to: count, by: 50) { try home.append(TL(Array(observed.events[i..<min(i + 50, count)])), to: .observed) }
        let file = home.file(.observed)
        func lines() throws -> Int { try Data(contentsOf: file).split(separator: 0x0A).count }
        // It grew past the threshold several times on the way, and was compacted each time.
        let before = try lines()
        #expect(before < count * 3 / 4)
        TaskJournal.compactObserved(run: "r1", home: home.url)
        let after = try lines()
        #expect(after < before && after < count * 2 / 3, "\(after) of \(count)")
        #expect(folds(home.read()) == folds(journal.events + observed.events))
        #expect(try home.attribute(.posixPermissions, file) == 0o600 && TaskJournal.runs(home: home.url) == ["r1"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: TaskJournal.directory(.observed, home: home.url).path) == ["r1.jsonl"])
        // Compacting again finds nothing more until more is written.
        #expect(TaskJournal.compactObserved(run: "r1", home: home.url) == 0)
    }

    /// Activity with other events between, or within the last hours, all stays.
    @Test func shortOrBusyFilesAreLeftAlone() {
        func left(_ script: String) -> (all: TL, kept: TL) {
            let tl = TL(script), drop = TaskCompaction.droppableActivity(journal: [], observed: tl.events)
            return (tl, TL(tl.events.indices.filter { !drop.contains($0) }.map { tl.events[$0] }))
        }
        for script in ["0 session to=600 every=30; add a\n15 progress a to=600 every=30", "0 session to=3h every=30"] {
            let (all, kept) = left(script)
            #expect(kept.events == all.events)
        }
        let (all, kept) = left("0 session to=6h every=30")
        #expect(kept.events.count < all.events.count && all.fold(6 * 3600) == kept.fold(6 * 3600))
    }

    /// What a session does after its end stays line by line, until it is seen starting again.
    @Test func activityAfterAnEndStays() {
        func dropped(_ then: String) -> [Double] {
            let observed = TL("""
            0       session to=1h every=30
            1h+1    end
            \(then)
            1h+30   session to=8h every=30
            """).events
            return TaskCompaction.droppableActivity(journal: [], observed: observed).map { observed[$0].at.timeIntervalSince(TL.t0) }
        }
        let ended = dropped("")
        #expect(!ended.isEmpty && ended.allSatisfy { $0 < 3600 })
        #expect(dropped("1h+2 spawn session:1 kind=session").contains { $0 > 3700 })
    }

    /// Activity may come without a token total: the last total before a task closes stays, or its
    /// tokens would go to the task started next.
    @Test func aTotalFollowedByNoneStays() {
        let all = TL("""
        0       session to=60 every=30; add a b
        1       start a
        30      activity session:1 tokens=1000
        60      activity session:1 tokens=2000
        90      activity session:1 to=120 every=30
        150     activity session:1 tokens=5000
        180     activity session:1
        185     done a
        186     start b
        210     activity session:1 tokens=9000
        8h      done b
        """)
        let drop = TaskCompaction.droppableActivity(journal: [], observed: all.events)
        let kept = TL(all.events.indices.filter { !drop.contains($0) }.map { all.events[$0] })
        #expect(!drop.isEmpty && kept.fold(8 * 3600) == all.fold(8 * 3600))
    }

    /// A crash can leave the last line without its newline: what's appended next still starts a line.
    @Test func compactingLeavesTheFileReadyForTheNextLine() throws {
        let home = Home()
        var all = TL("0 session to=8h every=30")
        // The file's last line is old activity, and unterminated.
        let late = TL([all.events.remove(at: all.events.count / 4)])
        try home.append(TL(all.events + late.events), to: .observed)
        try Data(contentsOf: home.file(.observed)).dropLast().write(to: home.file(.observed))
        #expect(TaskJournal.compactObserved(run: "r1", home: home.url) > 0)
        let before = home.read().count
        try home.append(late, to: .observed)
        #expect(home.read().count == before + 1)
    }
}
