import Testing
@testable import HeadroomCLI

/// T3 Code thread links: recorded by hooks and `headroom task` commands, once per thread.
@Suite(.serialized) struct ThreadLinkTests {
    @Test(arguments: Scenario.all(#"""
        hooks record the thread, once per thread
            $ T3CODE_THREAD_ID=406a057e T3CODE_HOME=~/t3 __CFBundleIdentifier=com.t3tools.t3code hook SubagentStart cwd=/Users/me/shop agent_id=a agent_type=Explore
            r1? run link=t3code://threads/a9730935-4d29/406a057e host=com.t3tools.t3code
            r1: 3 events; has run.meta link=t3code://threads/a9730935-4d29/406a057e
            $ T3CODE_THREAD_ID=406a057e T3CODE_HOME=~/t3 __CFBundleIdentifier=com.t3tools.t3code hook UserPromptSubmit cwd=/Users/me/shop      # again: nothing new
            r1: 4 events; last run.resume
            $ T3CODE_THREAD_ID=thread-2 T3CODE_HOME=~/t3 __CFBundleIdentifier=com.t3tools.t3code hook UserPromptSubmit cwd=/Users/me/shop
            r1? run link=t3code://threads/a9730935-4d29/thread-2
        outside T3 Code there is no link
            $ TERM_PROGRAM=ghostty hook SubagentStart agent_id=a agent_type=Explore
            r1? run link=nil
            r1: 2 events; first run.meta harness=claude-code host=ghostty
        commands record it too
            $ HEADROOM_RUN=p PWD=/Users/me/app T3CODE_THREAD_ID=406a057e T3CODE_HOME=~/t3 task plan <<< [{"id": "a"}]
            p? run link=t3code://threads/a9730935-4d29/406a057e
        """#, opening: "$ write ~/t3/userdata/environment-id <<< a9730935-4d29"))
    func links(_ scenario: Scenario) { Home().play(scenario) }

    /// Without a thread, without an environment id, or with ids that would bend the link: none.
    @Test(arguments: [
        (["T3CODE_THREAD_ID": "t1", "T3CODE_HOME": "/t3"], "t3code://threads/env-1/t1"),
        (["T3CODE_THREAD_ID": "t1", "HOME": "/Users/me"], "t3code://threads/env-home/t1"), // T3 Code's home defaults to ~/.t3
        (["T3CODE_HOME": "/t3"], nil),
        (["T3CODE_THREAD_ID": "t1", "T3CODE_HOME": "/elsewhere"], nil),
        (["T3CODE_THREAD_ID": "../t1?x=1", "T3CODE_HOME": "/t3"], nil),
        (["T3CODE_THREAD_ID": "t1", "T3CODE_HOME": "/bent"], nil),
        (["T3CODE_THREAD_ID": String(repeating: "t", count: 129), "T3CODE_HOME": "/t3"], nil),
    ]) func linksNeedAThreadAndAnEnvironment(environment: [String: String], link: String?) {
        let files = ["/t3/userdata/environment-id": "env-1\n", "/Users/me/.t3/userdata/environment-id": "env-home", "/bent/userdata/environment-id": "env/../x"]
        #expect(ThreadLink.current(environment: environment) { files[$0] } == link)
    }
}
