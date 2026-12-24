import Foundation
import Testing
@testable import HeadroomCLI
@testable import HeadroomKit

/// `headroom task hook`, which a harness calls, and `headroom hooks`, which has it called.
@Suite(.serialized) struct HookTests {
    @Test(arguments: Scenario.all(#"""
        a subagent starts and stops
            $ hook SubagentStart session_id=abc transcript_path=/x.jsonl cwd=/Users/me/shop agent_id=agent-def456 agent_type=Explore
            silent
            abc: first run.meta project=shop harness=claude-code cwd=/Users/me/shop src=hook
            abc: last attempt.upsert attempt=agent:def456 kind=agent agent_type=Explore src=hook
            $ hook SubagentStop session_id=abc stop_hook_active=false agent_id=def456 agent_type=Explore last_assistant_message=done background_tasks=[]
            abc: last attempt.end attempt=agent:def456 outcome=ok src=hook
            $ hook SubagentStop session_id=abc agent_id=zzz agent_type=""              # the harness's own helpers have no type: ignored
            abc: 3 events
            abc? ~agent-def456 done !confirmed title=Explore
        notifications, prompts, stops and ends
            $ task add api --title API; hook Notification notification_type=permission_prompt title="Permission needed" message="Claude needs your permission to use Bash"
            r1: last task.wait for=input note="Claude needs your permission to use Bash"
            $ hook Notification notification_type=idle_prompt agent_id=a9
            r1: last task.wait attempt=agent:a9 for=input note=idle_prompt; 4 events
            $ hook Notification notification_type=auth_success message=ok
            r1: 4 events
            $ hook UserPromptSubmit prompt="go on" permission_mode=default
            r1: last run.resume
            $ hook Stop stop_hook_active=false last_assistant_message=x background_tasks=[{"id":"t","type":"shell"}] session_crons=[]
            r1: last run.stop
            $ hook SessionEnd reason=other
            r1: last run.end
        Codex asks with PermissionRequest, and its harness comes from the flag
            $ hook SubagentStart session_id=cx agent_id=k1 agent_type=worker turn_id=t1 model=gpt --harness codex
            $ hook PermissionRequest session_id=cx tool_name=shell tool_input={} --harness codex
            cx: first run.meta harness=codex; last task.wait for=input note="permission for shell"
        lifecycle events alone never create a run
            $ hook Stop stop_hook_active=false; hook UserPromptSubmit; hook SessionStart source=clear cwd=/Users/me/shop
            r1: 0 events
        a hook reports into the run its session's commands do
            $ HEADROOM_RUN=mine task add a --title A
            $ HEADROOM_RUN=mine hook SubagentStart session_id=sess agent_id=x agent_type=Explore
            mine: last attempt.upsert attempt=agent:x kind=agent agent_type=Explore
            $ HEADROOM_RUN=mine hook Stop session_id=null                       # with no session id the environment still names it
            mine: last run.stop
            $ HEADROOM_RUN=mine hook SubagentStart session_id=sess agent_id=y agent_type=Explore --run flagged        # --run beats both
            flagged: last attempt.upsert attempt=agent:y kind=agent agent_type=Explore
            sess: 0 events
        an enforcing Stop blocks once for tasks nobody is on
            $ task add api --title API; task add docs --title Docs; task start api
            $ hook Stop stop_hook_active=false                                  # not enforcing
            silent
            $ hook Stop stop_hook_active=false --enforce
            json decision=block
            says api "running in the background"
            omits docs
            r1: last run.stop blocked=true
            $ hook Stop stop_hook_active=false --enforce                        # never twice in a row, whatever the harness says
            silent
            +1m
            $ task progress api --note "running in the background"              # reporting on it answers the block for this turn
            $ hook Stop stop_hook_active=true --enforce                         # (and the harness's own guard holds)
            silent
            $ hook Stop stop_hook_active=false --enforce
            silent
            +1m
            $ hook UserPromptSubmit
            +1m
            $ hook Stop stop_hook_active=false --enforce                        # a new turn ends with it still running: sent back again
            json decision=block
            +1m
            $ hook UserPromptSubmit
            +1m
            $ hook Stop stop_hook_active=false background_tasks=[{"id":"b1","type":"agent"}] --enforce         # unless work goes on in the background
            silent
            r1: last run.stop
            $ task done api; task start docs; hook SubagentStart agent_id=w agent_type=general-purpose
            $ harness attempt.upsert attempt=agent:w tag=docs
            $ hook Stop stop_hook_active=false --enforce                        # or an agent is on it
            silent
        SessionStart hands back the tree, or points at an earlier run
            $ CLAUDE_CODE_SESSION_ID=r1 PWD=/Users/me/shop task plan <<< {"title": "Refactor auth", "tasks": [{"id": "api", "children": [{"id": "tests"}]}]}
            $ hook SessionStart source=startup cwd=/Users/me/shop
            silent
            $ hook SessionStart source=compact cwd=/Users/me/shop
            json hookSpecificOutput.hookEventName=SessionStart hookSpecificOutput.keys=additionalContext,hookEventName
            says "run r1 \\\"Refactor auth\\\"" "  tests" "Keep reporting"
            $ hook SessionStart source=clear session_id=s2 cwd=/Users/me/shop
            says "headroom task adopt r1"
            $ hook SessionStart source=clear session_id=s2 cwd=/Users/me/elsewhere
            silent
            $ hook SessionStart source=compact session_id=s2 cwd=/Users/me/shop
            silent
            s2: 0 events                                                        # it never starts a run
        hooks record where the session runs
            $ __CFBundleIdentifier=com.googlecode.iterm2 hook SubagentStart cwd=/Users/me/shop agent_id=a agent_type=Explore
            r1: first run.meta project=shop harness=claude-code host=com.googlecode.iterm2 cwd=/Users/me/shop
            $ __CFBundleIdentifier=com.googlecode.iterm2 hook SessionEnd cwd=/Users/me/shop         # the same place again: nothing new
            r1: 3 events; last run.end
            $ TERM_PROGRAM=vscode hook UserPromptSubmit cwd=/Users/me/shop/web
            r1: 5 events; has run.meta host=vscode cwd=/Users/me/shop/web
            $ HEADROOM_RUN=p TERM_PROGRAM=ghostty PWD=/Users/me/app task plan <<< [{"id": "a"}]
            p: first run.meta project=app host=ghostty cwd=/Users/me/app
            $ HEADROOM_RUN=p TERM_PROGRAM=ghostty PWD=/Users/me/api task plan <<< [{"id": "b"}]
            p? run cwd=/Users/me/api
        """#))
    func hooks(_ scenario: Scenario) { Home().play(scenario) }

    @Test(arguments: ["", "not json", "[]", "{}", #"{"hook_event_name": 7}"#, #"{"hook_event_name": "Stop"}"#, #"{"hook_event_name": "PreToolUse", "session_id": "s"}"#,
                      #"{"hook_event_name": "Notification", "session_id": "s", "notification_type": null}"#, #"{"hook_event_name": "SubagentStart", "session_id": "s"}"#,
                      #"{"hook_event_name": "SubagentStart", "session_id": 12, "agent_id": "x"}"#])
    func oddInputNeverFails(_ payload: String) {
        let h = Home("$ HEADROOM_RUN= task hook <<< \(payload)\nsilent")
        #expect(TaskJournal.runs(home: h.url).isEmpty)
    }

    @Test func everyHarnessHasItsOwnHeartbeat() {
        let h = Home()
        #expect(HookInstaller.lastEvent(.claudeCode, store: h.url) == nil)
        h.play("$ hook Stop")
        let claude = h.now
        h.play("+30\n$ hook Stop --harness codex")
        #expect(HookInstaller.lastEvent(.claudeCode, store: h.url) == claude && HookInstaller.lastEvent(.codex, store: h.url) == h.now)
    }
}

@Suite(.serialized) struct HooksInstallTests {
    /// A `headroom` in this home, so that hooks don't point at the test runner.
    static let opening = "$ write ~/.local/bin/headroom <<< #!/bin/sh"

    @Test(arguments: Scenario.all(#"""
        new files, files that can't be read, and Codex
            $ hooks install --settings ~/new/settings.json
            says "Installed Headroom hooks" "/.local/bin/headroom task hook"
            $ cat ~/new/settings.json
            json hooks.Stop.hooks.command="~/.local/bin/headroom task hook"
            1$ cat ~/new/settings.json.headroom-backup                          # there was nothing to back up
            $ hooks uninstall --settings ~/new/settings.json; cat ~/new/settings.json
            says "{" "}"
            omits "\""
            $ write ~/bad.json <<< { not json
            1$ hooks install --settings ~/bad.json
            $ cat ~/bad.json
            = { not json
            $ hooks install --codex; cat ~/.codex/hooks.json
            json hooks.keys=PermissionRequest,SessionEnd,SessionStart,Stop,SubagentStart,SubagentStop,UserPromptSubmit permissions=nil
            json hooks.Stop.hooks.command="~/.local/bin/headroom task hook --harness codex"
            $ hooks status --codex
            says "All 7 installed"
            $ hooks install; cat ~/.claude/settings.json
            64$ hooks bogus; hooks install --wat
            $ hooks --help
            says --codex
        a hooks entry that isn't what it should be is left alone
            $ write ~/s.json <<< {"hooks": {"Stop": {"command": "say done"}}}
            1$ hooks install --settings ~/s.json
            $ cat ~/s.json
            = {"hooks": {"Stop": {"command": "say done"}}}
            $ write ~/s.json <<< {"hooks": ["say done"]}
            1$ hooks install --settings ~/s.json
            $ cat ~/s.json
            = {"hooks": ["say done"]}
        an unchanged file is never rewritten, so its formatting survives
            $ write ~/s.json <<< {"b":1,   "a":2}
            $ hooks uninstall --settings ~/s.json
            says "No Headroom hooks"
            $ cat ~/s.json
            = {"b":1,   "a":2}
        config directories and instructions
            $ HEADROOM_RUN= CLAUDE_CONFIG_DIR=~/conf hooks install --instructions
            $ cat ~/conf/settings.json; cat ~/conf/CLAUDE.md
            says "headroom task guide"
            $ CLAUDE_CONFIG_DIR=~/conf hooks status
            says "All 7 installed" "Agent instructions: in"
            $ CLAUDE_CONFIG_DIR=~/conf hooks uninstall --instructions
            says "Removed Headroom's instructions"
            $ CODEX_HOME=~/cx hooks install --codex; cat ~/cx/hooks.json
        a symlinked settings file stays a link, and its target is written
            $ write ~/dotfiles/claude.json <<< {"model": "opus"}
            $ link ~/.claude/settings.json ../dotfiles/claude.json
            $ hooks install; cat ~/dotfiles/claude.json.headroom-backup; cat ~/dotfiles/claude.json
            says "task hook"
        """#, opening: opening))
    func install(_ scenario: Scenario) throws {
        let h = Home()
        h.play(scenario)
        if scenario.testDescription.contains("symlink") {
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: h.url.path + "/.claude/settings.json") == "../dotfiles/claude.json")
        }
    }

    @Test func installIsIdempotentAndKeepsEverythingElse() throws {
        let original = #"{"model": "opus", "permissions": {"allow": ["Bash(ls)"]}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say done"}]}], "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "/x/lint.sh"}]}]}}"#
        let h = Home(Self.opening + "\n" + #"""
            $ write ~/.claude/settings.json <<< \#(original)
            $ hooks install
            says "Installed Headroom hooks"
            $ cat ~/.claude/settings.json
            starts "{\n  \"model\": \"opus\",\n  \"permissions\": {"
            json model=opus permissions.allow="Bash(ls),Bash(headroom task:*)" hooks.SessionStart.matcher=resume|clear|compact
            json hooks.keys=Notification,PreToolUse,SessionEnd,SessionStart,Stop,SubagentStart,SubagentStop,UserPromptSubmit
            json hooks.Stop.hooks.command="say done,~/.local/bin/headroom task hook" hooks.PreToolUse.hooks.command=/x/lint.sh
            """#)
        let settings = try JSONSerialization.jsonObject(with: Data(h.out.utf8)) as? NSDictionary, installed = h.out
        let notified = (settings?.value(forKeyPath: "hooks.Notification.matcher") as? [String])?.first?.split(separator: "|")
        #expect(notified.map(Set.init)?.isSuperset(of: ["permission_prompt", "idle_prompt"]) == true)
        h.play(#"""
            $ hooks install
            says "already installed"
            $ cat ~/.claude/settings.json
            """#)
        #expect(h.out == installed)
        h.play(#"""
            $ hooks install --enforce; cat ~/.claude/settings.json
            json hooks.Stop.hooks.command="say done,~/.local/bin/headroom task hook --enforce"
            $ hooks status
            says "✓ SubagentStart" "All 7 installed" "no hook has run yet" --enforce "without a permission prompt"
            $ hooks uninstall
            says Removed
            $ hooks uninstall
            says "No Headroom hooks"
            $ hooks status
            says "Not installed"
            $ cat ~/.claude/settings.json
            """#)
        func object(_ json: String) throws -> NSDictionary? { try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary }
        #expect(try object(h.out) == object(original))
        // Still the file from before Headroom: neither the reinstall nor the uninstall replaced it.
        h.play("$ cat ~/.claude/settings.json.headroom-backup\n= \(original)")
    }

    @Test func aPathWithSpacesIsQuoted() {
        let h = Home()
        #expect(HooksCommand.run(["install", "--project"], ctx: h.ctx(env: ["HOME": h.url.path, "PWD": h.url.path + "/proj"]), executable: "/a b/headroom") == 0)
        h.play("$ cat ~/proj/.claude/settings.json\njson hooks.Stop.hooks.command=\"'/a b/headroom' task hook\"")
    }

    @Test(arguments: ["/opt/homebrew/bin/headroom task hook": true, "headroom task hook --enforce": true, "'/a b/headroom' task hook": true,
                      "headroom tasks": false, "/x/not-headroom task hook": false, "echo headroom task hook": false])
    func recognisesOnlyOurCommands(_ command: String, ours: Bool) { #expect(HookInstaller.isOurs(command) == ours) }
}
