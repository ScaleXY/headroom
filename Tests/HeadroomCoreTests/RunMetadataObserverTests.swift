import Foundation
import HeadroomKit
import Testing
@testable import HeadroomCore

private extension Transcript {
    /// A title line: Claude Code's own ("ai") or the one the user gave ("custom").
    func title(_ title: String, _ kind: String = "ai") -> String {
        Fx.line(["type": kind + "-title", "sessionId": session, kind + "Title": title])
    }

    /// A bare user line that names the branch.
    func onBranch(_ branch: String, _ content: String) -> String {
        Fx.line(["type": "user", "sessionId": session, "gitBranch": branch, "message": ["role": "user", "content": content]])
    }
}

@Suite struct RunMetadataObserverTests {
    @Test func claudeUsesTheLatestCustomTitleAndBranchOnTheMainSession() async throws {
        let h = try ObserverHome(), s = h.session("titles"), a = s.agent("a1")
        try h.logs.write("work/.git/config", """
        [remote "upstream"]
            url = https://github.example/fallback/other.git
        [remote "origin"]
            url = https://github.example/ScaleXY/headroom.git
        """)
        try h.logs.write("work/sub/file", "")
        try s.write([
            s.assistant(1, "main", [Fx.agentCall("tu", "Helper description")], extra: ["cwd": h.logs.path("work/sub"), "gitBranch": "initial"]),
            s.result(2, "tu", "launched", ["status": "async_launched", "agentId": "a1"]),
            s.title("Harness title"),
        ])
        try a.write([a.assistant(3, "child", [Fx.text("Child message")], extra: ["gitBranch": "child-branch"]), s.title("Child title", "custom")])
        let observer = await h.scanned()
        #expect(s.run?.bestTitle == "Harness title")
        #expect(s.run?.repo == "ScaleXY/headroom" && s.run?.branch == "initial")
        #expect(s.events.attempt("agent:a1")?.title == "Helper description")

        let renamed = [s.assistant(0.5, "older", []), s.title("Temporary title", "custom"), s.title("New custom title", "custom"),
                       s.onBranch("feature/titles", "secret prompt")]
        #expect(try await s.append(renamed, ingest: observer).events == 1)
        let ignored = [s.title("Later harness title"), Fx.line(["type": "agent-name", "sessionId": "titles", "agentName": "Ignored title"])]
        #expect(try await s.append(ignored, ingest: observer).events == 0)
        #expect(s.run?.bestTitle == "New custom title" && s.run?.branch == "feature/titles")
        #expect(s.events.ops("run.meta").count == 2)
        #expect(!h.allBytes().contains("secret prompt"))
    }

    /// Claude Code rewrites its own title as the session goes on: the latest one names the run.
    @Test func theLatestAITitleWins() async throws {
        let h = try ObserverHome(), s = h.session("retitled")
        // A session that spawned an agent is a run.
        try s.write([s.launch(1, "tu", "a1"), s.title("First guess"), s.title("Fix the refund webhook")])
        await h.scanned()
        #expect(s.run?.sessionTitle == "Fix the refund webhook")
    }

    /// A long line (a tool result) isn't scanned for the branch; a short one gives it.
    @Test func theBranchComesFromShortLines() async throws {
        let h = try ObserverHome(), s = h.session("branch")
        let big = String(repeating: "x", count: 70 * 1024)
        try s.write([s.launch(1, "tu", "a1"), s.onBranch("feature/short", "ok"), s.onBranch("from-a-huge-line", big)])
        await h.scanned()
        #expect(s.run?.branch == "feature/short")
    }

    @Test(arguments: [
        "https://user:password@github.example/group/ScaleXY/headroom.git",
        "git@github.example:ScaleXY/headroom.git",
        "ssh://git@github.example:2222/group/ScaleXY/headroom",
    ])
    func claudeReadsRemoteURLFormsAndCachesTheResult(_ remote: String) async throws {
        let h = try ObserverHome(), s = h.session("repo-test")
        let config = "work/.git/config"
        try h.logs.write(config, "[remote \"upstream\"]\nurl = \"\(remote)\"\n")
        try h.declare("repo-test")
        try s.write([s.assistant(1, "first", [], extra: ["cwd": h.logs.path("work")])])
        let observer = await h.scanned()
        #expect(s.run?.repo == "ScaleXY/headroom")
        #expect(!h.allBytes().contains(remote))

        try h.logs.write(config, "[remote \"origin\"]\nurl = git@github.example:other/repo.git\n")
        try await s.append([s.title("Renamed")], ingest: observer)
        #expect(s.run?.repo == "ScaleXY/headroom")
    }

    @Test func claudeFollowsWorktreeCommonDirectoriesAndHandlesNoGit() async throws {
        let h = try ObserverHome()
        try h.logs.write("primary/.git/config", "[remote \"origin\"]\nurl = git@github.example:ScaleXY/headroom.git\n")
        try h.logs.write("primary/.git/worktrees/feature/commondir", "../..\n")
        try h.logs.write("feature/.git", "gitdir: ../primary/.git/worktrees/feature\n")
        try h.logs.write("plain/file", "")
        for id in ["feature", "plain"] {
            try h.declare(id)
            try h.session(id).write([h.session(id).assistant(1, "first", [], extra: ["cwd": h.logs.path(id)])])
        }
        await h.scanned()
        #expect(h.fold("feature")?.repo == "ScaleXY/headroom")
        let plain = try #require(h.fold("plain"))
        #expect(plain.repo == nil)
    }

    @Test func olderObserverCursorsBackfillMetadataWithoutReplayingActivity() async throws {
        let h = try ObserverHome(), id = "older", s = h.session(id)
        try h.declare(id)
        try s.write([s.assistant(1, "first", tokens: 10, [])])
        await h.scanned()
        let original = try #require(s.run)

        // Simulate a v1 cursor already past metadata lines its reader ignored.
        try await s.append([s.title("Existing session title")])
        let url = TaskObserver.stateURL(home: h.home)
        var saved = try PropertyListDecoder().decode(ObserverState.self, from: Data(contentsOf: url))
        let path = try #require(saved.files.keys.first)
        saved.files[path]?.readRunMetadata = nil
        saved.files[path]?.offset = Int64(try Data(contentsOf: URL(fileURLWithPath: path)).count)
        try PropertyListEncoder().encode(saved).write(to: url)

        let report = await h.observer().scan(since: .distantFuture)
        let updated = try #require(s.run)
        #expect(report.events == 1 && updated.bestTitle == "Existing session title")
        #expect(updated.tokens == original.tokens && updated.updatedAt == original.updatedAt)
    }

    @Test func codexReadsTitlesIncrementallyAcrossRestartsAndFileChanges() async throws {
        let h = try ObserverHome(), rollout = h.codex("titles"), index = LogFile(h, ".codex/session_index.jsonl"), id = "codex-titles"
        func entry(_ name: String, id: String = "codex-titles") -> String {
            Fx.line(["id": id, "thread_name": name, "updated_at": Fx.ts(0)])
        }
        try index.write([entry("Initial title"), entry("Other thread", id: "different")])
        let observer = h.observer()
        // The title can be indexed before the rollout is found.
        #expect(await observer.ingest(paths: []).events == 0)
        try h.declare(id)
        try rollout.write([#"{"timestamp":"\#(Fx.ts(1))","type":"session_meta","payload":{"id":"\#(id)","cwd":"/tmp/headroom","git":{"branch":"feature/titles","commit_hash":"abc","repository_url":"ssh://git@github.example/ScaleXY/headroom.git"}}}"# + "\n"])
        _ = await observer.ingest(paths: [rollout.path])
        #expect(h.fold(id)?.bestTitle == "Initial title")
        #expect(h.fold(id)?.repo == "ScaleXY/headroom" && h.fold(id)?.branch == "feature/titles")
        await observer.flush()

        let restarted = h.observer()
        #expect(await restarted.ingest(paths: [index.path]).events == 0)
        try await index.append([String(entry("Newer title").dropLast())])
        #expect(await restarted.poll().events == 0)
        try await index.append(["\n"])
        #expect(await restarted.poll().events == 1)
        #expect(h.fold(id)?.bestTitle == "Newer title")
        #expect(await restarted.ingest(paths: [index.path]).events == 0)

        // A shorter file on the same inode, then an atomic replacement with a larger file.
        try index.write([entry("Short file title")])
        #expect(await restarted.poll().events == 1)
        let replacement = entry("Different thread in a larger replacement file", id: "other") + entry("Replaced file title")
        try Data(replacement.utf8).write(to: URL(fileURLWithPath: index.path), options: .atomic)
        #expect(await restarted.poll().events == 1)
        #expect(h.fold(id)?.bestTitle == "Replaced file title")
        #expect(h.events(id).ops("run.meta").count == 4)
        #expect(await restarted.poll().events == 0)
    }
}
