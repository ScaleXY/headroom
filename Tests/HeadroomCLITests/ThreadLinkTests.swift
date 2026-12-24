import Foundation
import Testing
@testable import HeadroomCLI
import HeadroomKit

/// T3 Code thread links: recorded by hooks and `headroom task` commands, once per thread.
@Suite struct ThreadLinkTests {
    let env = "a9730935-4d29-4b11-bbc5-cb4f23d15103", thread = "406a057e-bf17-48c1-978b-e1bbe48e9ecf"

    func t3(_ h: Home) throws -> [String: String] {
        let home = h.url.appendingPathComponent("t3home", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("userdata"), withIntermediateDirectories: true)
        try Data("\(env)\n".utf8).write(to: home.appendingPathComponent("userdata/environment-id"))
        return ["__CFBundleIdentifier": "com.t3tools.t3code", "T3CODE_THREAD_ID": thread, "T3CODE_HOME": home.path]
    }

    func links(_ h: Home, _ run: String) -> [String] {
        h.events(run).compactMap { if case .meta(_, _, _, _, _, _, _, _, let l) = $0.op { l } else { nil } }
    }

    @Test func hooksRecordTheThreadOncePerThread() throws {
        let h = Home(), env = try t3(h), link = "t3code://threads/\(self.env)/\(thread)"
        _ = h.run(["task", "hook"], env: env, stdin: #"{"session_id": "s", "cwd": "/Users/me/shop", "hook_event_name": "SubagentStart", "agent_id": "a", "agent_type": "Explore"}"#)
        #expect(h.fold("s")?.link == link && h.fold("s")?.host == "com.t3tools.t3code")
        // The same thread again: nothing new. Another thread: its link.
        _ = h.run(["task", "hook"], env: env, stdin: #"{"session_id": "s", "cwd": "/Users/me/shop", "hook_event_name": "UserPromptSubmit"}"#)
        #expect(links(h, "s") == [link])
        _ = h.run(["task", "hook"], env: env.merging(["T3CODE_THREAD_ID": "thread-2"]) { _, b in b },
                  stdin: #"{"session_id": "s", "cwd": "/Users/me/shop", "hook_event_name": "UserPromptSubmit"}"#)
        #expect(h.fold("s")?.link == "t3code://threads/\(self.env)/thread-2")
        // Outside T3 Code: no link.
        _ = h.run(["task", "hook"], env: ["TERM_PROGRAM": "ghostty"], stdin: #"{"session_id": "o", "hook_event_name": "SubagentStart", "agent_id": "a", "agent_type": "Explore"}"#)
        #expect(h.fold("o")?.link == nil && links(h, "o").isEmpty)
    }

    @Test func commandsRecordItToo() throws {
        let h = Home(), env = try t3(h)
        h.run(["task", "plan"], env: env.merging(["HEADROOM_RUN": "p", "PWD": "/Users/me/app"]) { _, b in b }, stdin: #"[{"id": "a"}]"#)
        #expect(h.fold("p")?.link == "t3code://threads/\(self.env)/\(thread)")
    }

    @Test func linksNeedAThreadAndAnEnvironment() {
        let files = ["/t3/userdata/environment-id": "env-1\n", "/Users/me/.t3/userdata/environment-id": "env-home"]
        let read: (String) -> String? = { files[$0] }
        #expect(ThreadLink.current(environment: ["T3CODE_THREAD_ID": "t1", "T3CODE_HOME": "/t3"], read: read) == "t3code://threads/env-1/t1")
        // T3 Code's home defaults to ~/.t3.
        #expect(ThreadLink.current(environment: ["T3CODE_THREAD_ID": "t1", "HOME": "/Users/me"], read: read) == "t3code://threads/env-home/t1")
        // No thread, no environment id, or ids that would bend the link: none.
        #expect(ThreadLink.current(environment: ["T3CODE_HOME": "/t3"], read: read) == nil)
        #expect(ThreadLink.current(environment: ["T3CODE_THREAD_ID": "t1", "T3CODE_HOME": "/elsewhere"], read: read) == nil)
        #expect(ThreadLink.current(environment: ["T3CODE_THREAD_ID": "../t1?x=1", "T3CODE_HOME": "/t3"], read: read) == nil)
        #expect(ThreadLink.current(environment: ["T3CODE_THREAD_ID": "t1", "T3CODE_HOME": "/t3"], read: { _ in "env/../x" }) == nil)
    }
}
