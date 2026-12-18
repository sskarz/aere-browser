@testable import Aere_Browser
import AereAgentKit
import Foundation
import XCTest

/// (PR 2, agent commands, as in each terminal) Codex's "/" menu from its own app-server (skills, /compact, /review,
/// /mcp, /status, /goal, /fork) against the fake `--codex`; OpenCode's commands followed through its session store
/// (OpenCode 2.6.1 ends their ACP turn at once); each agent's terminal commands that are Aere's controls; and the skill
/// folders watched while a chat runs.
extension AgentPaneUnitTests {
    private func commands(_ log: AgentChatLog) -> [AgentChatCommand] {
        log.events.compactMap { if case .commands(let list) = $0 { list } else { nil } }.last ?? []
    }

    private func notices(_ log: AgentChatLog) -> [String] {
        log.events.compactMap { if case .notice(let text) = $0 { text } else { nil } }
    }

    // MARK: Codex

    func testCodexListsItsBuiltinsAndItsSkillsAndRefreshesOnSkillsChanged() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        _ = await waitUntil { !self.commands(log).isEmpty }
        let names = commands(log).map(\.name)
        XCTAssertEqual(names, ["compact", "review", "mcp", "status", "goal", "fork", "skills", "probe-skill"],
                       "the built-ins that have an app-server call, then the enabled skills")
        XCTAssertEqual(commands(log).last?.description, "Answers PROBE", "a skill's short description")
        XCTAssertFalse(names.contains("init"), "/init is a canned prompt: not listed")
        XCTAssertFalse(names.contains("diff"), "/diff runs git: not listed")

        // A skill added on disk: codex says skills/changed and the list is read again.
        try await ask(client, "addskill")
        let refreshed = await waitUntil { self.commands(log).contains { $0.name == "new-skill" } }
        XCTAssertTrue(refreshed, "\(log.events)")
        await client.close()
    }

    func testCodexRunsASkillAsItsTerminalDoes() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        _ = await waitUntil { !self.commands(log).isEmpty }
        try await ask(client, "/probe-skill echo this")
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertEqual(log.text, "[text] $probe-skill echo this\n[skill]\n", "`$name …` text and the skill item")
        // Not a skill or a built-in: as typed.
        try await ask(client, "/nothing echo")
        _ = await waitUntil { log.turnEnds.count == 2 }
        XCTAssertTrue(log.text.hasSuffix("[text] /nothing echo\n"), log.text)
        await client.close()
    }

    func testCodexCompactAndReviewAreItsOwnTurns() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        _ = await waitUntil { !self.commands(log).isEmpty }

        let compacted = try await ask(client, "/compact")
        XCTAssertEqual(compacted, .endTurn)
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertEqual(log.toolUpdates.last?.title, "Summarized the conversation")

        let reviewed = try await ask(client, "/review the README wording")
        XCTAssertEqual(reviewed, .endTurn)
        _ = await waitUntil { log.turnEnds.count == 2 }
        XCTAssertEqual(log.text, "Review of the README wording: no issues found.", "the review's answer comes whole")
        let row = try XCTUnwrap(log.toolCalls.last)
        XCTAssertEqual(row.title, "Review: the README wording")
        XCTAssertEqual(log.toolUpdates.last?.status, .completed)

        // No instructions: the uncommitted changes.
        try await ask(client, "/review")
        _ = await waitUntil { log.turnEnds.count == 3 }
        XCTAssertTrue(log.text.hasSuffix("Review of current changes: no issues found."), log.text)
        await client.close()
    }

    func testCodexMCPListsServersWithASignInLinkAndSaysWhenSignedIn() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        _ = await waitUntil { !self.commands(log).isEmpty }
        try await ask(client, "/mcp")
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertTrue(log.text.contains("- **aere**: connected · 2 tools"), log.text)
        XCTAssertTrue(log.text.contains("- **linear**: needs sign-in · `/mcp login linear`"), log.text)
        XCTAssertTrue(notices(log).isEmpty, "listing starts no sign-in")
        try await ask(client, "/mcp login linear")
        _ = await waitUntil { log.turnEnds.count == 2 }
        XCTAssertTrue(log.text.hasSuffix("[Sign in to linear](https://auth.example.test/authorize?server=linear)"), log.text)
        let signedIn = await waitUntil { self.notices(log) == ["Signed in to linear."] }
        XCTAssertTrue(signedIn, "\(log.events)")

        try await ask(client, "/mcp verbose")
        _ = await waitUntil { log.turnEnds.count == 3 }
        XCTAssertTrue(log.text.contains("navigate, tabs"), log.text)
        await client.close()
    }

    func testCodexStatusGoalAndFork() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        _ = await waitUntil { !self.commands(log).isEmpty }
        try await ask(client, "/status")
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertTrue(log.text.contains("**Status**"), log.text)
        XCTAssertTrue(log.text.contains("- Permissions:"), log.text)
        XCTAssertTrue(log.text.contains("- Folder: \(scratch.folder.path)"), log.text)

        for (typed, answer) in [("/goal", "No goal set."), ("/goal Ship the README fix", "Goal set: Ship the README fix"),
                                ("/goal", "Goal (active): Ship the README fix"), ("/goal pause", "Goal paused."),
                                ("/goal clear", "Goal cleared."), ("/goal", "No goal set.")] {
            let before = log.text.count
            let ends = log.turnEnds.count
            try await ask(client, typed)
            _ = await waitUntil { log.turnEnds.count == ends + 1 }
            XCTAssertEqual(String(log.text.dropFirst(before)), answer, typed)
        }
        // Only what was typed is the command: a selection that comes with it is never read as its words.
        let before = log.text.count
        _ = try await client.prompt([.text("/goal"), .text("a picked selection")])
        _ = await waitUntil { log.turnEnds.count == 8 }
        XCTAssertEqual(String(log.text.dropFirst(before)), "No goal set.")

        // An active goal makes Codex start turns of its own: they show as the agent working outside a prompt.
        try await ask(client, "/goal keep working")
        let worked = await waitUntil { log.text.hasSuffix("Working on the goal.") || log.text.contains("Working on the goal.") }
        XCTAssertTrue(worked, log.text)
        let background = log.events.compactMap { if case .background(_, let inTurn) = $0 { inTurn } else { nil } }
        XCTAssertEqual(background, [true, false], "\(log.events)")
        XCTAssertEqual(log.turnEnds.count, 9, "its own turn ends none of ours")

        try await ask(client, "/fork")
        let forked = await waitUntil { log.events.contains { if case .forkedSession("thr-fork") = $0 { true } else { false } } }
        XCTAssertTrue(forked, "\(log.events)")
        await client.close()
    }

    // MARK: OpenCode

    func testOpenCodeACommandsRunIsFollowedToItsEnd() async throws {
        let scratch = try makeScratch()
        let saved = AgentOpenCodeFollow.interval
        AgentOpenCodeFollow.interval = .milliseconds(50)
        defer { AgentOpenCodeFollow.interval = saved }
        // OpenCode's own executable runs `api …`: the fake behind a wrapper, as `opencode` is.
        let wrapper = scratch.folder.appendingPathComponent("opencode")
        try "#!/bin/sh\nexec /usr/bin/python3 '\(try fakeAgentScript.path)' \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        var launch = try fakeLaunch(["--opencode"], scratch: scratch)
        launch.executable = wrapper
        launch.arguments = ["--acp", "--opencode"]
        let client = ACPClient(launch: launch, projectFolder: nil)
        let log = AgentChatLog(client)
        let info = try await client.start()
        XCTAssertEqual(info.name, "OpenCode")
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil))

        let reason = try await ask(client, "/review the README wording")
        XCTAssertEqual(reason, .endTurn)
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertEqual(log.text, "The README has one typo: teh.", "the answer, as it grew")
        XCTAssertEqual(log.toolCalls.first?.title, "git diff")
        XCTAssertEqual(log.toolCalls.first?.kind, "execute")
        XCTAssertEqual(log.toolUpdates.last?.status, .completed)
        XCTAssertEqual(log.toolUpdates.last?.output, "README.md | 2 +-")

        // A run that ends badly says so.
        _ = try await ask(client, "/review fail")
        _ = await waitUntil { log.turnEnds.count == 2 }
        XCTAssertEqual(log.failures.last, "OpenCode couldn't finish the command (error).")
        // OpenCode's own words, when it said what went wrong.
        _ = try await ask(client, "/review limit")
        _ = await waitUntil { log.turnEnds.count == 3 }
        XCTAssertEqual(log.failures.last, "Free usage limit reached. Switch models.")
        // A plain message isn't followed.
        _ = try await ask(client, "hello")
        _ = await waitUntil { log.turnEnds.count == 4 }
        XCTAssertTrue(log.text.hasSuffix("ok: hello"), log.text)
        await client.close()
    }

    func testOpenCodeMessagesBecomeEventsOnce() {
        var seen = AgentOpenCodeFollow.Seen()
        let tool: [String: Any] = ["type": "tool", "id": "t1", "name": "read",
                                   "state": ["status": "running", "input": ["filePath": "/x/README.md"]]]
        var page: [[String: Any]] = [
            ["id": "a1", "type": "assistant", "time": ["created": 2000.0], "content": [tool, ["type": "text", "text": "Hel"]]],
            ["id": "u1", "type": "user", "time": ["created": 1500.0], "text": "/review"],
            // The run before, which ended just inside the window: not this one's end.
            ["type": "idle", "outcome": "failed", "time": ["created": 1200.0]],
            ["id": "old", "type": "assistant", "time": ["created": 10.0], "content": [["type": "text", "text": "earlier"]]],
        ]
        var step = AgentOpenCodeFollow.events(from: page, since: 1000, seen: &seen)
        XCTAssertNil(step.outcome)
        XCTAssertEqual(step.events.count, 2, "a tool, the text; nothing from before the command")
        XCTAssertEqual(AgentOpenCodeFollow.toolCall(tool)?.title, "Read /x/README.md")
        // Again with more text and an end: only what's new.
        page[0]["content"] = [tool, ["type": "text", "text": "Hello"], ["type": "text", "text": "Second"]]
        page.insert(["type": "idle", "outcome": "succeeded", "time": ["created": 3000.0]], at: 0)
        step = AgentOpenCodeFollow.events(from: page, since: 1000, seen: &seen)
        XCTAssertEqual(step.outcome, "succeeded")
        let texts = step.events.compactMap { if case .messageChunk(let text) = $0 { text } else { nil } }
        XCTAssertEqual(texts, ["lo", "\n\nSecond"])
    }

    // MARK: Aere's controls

    func testEachAgentGetsItsOwnTerminalsControlsUnlessItSentThem() {
        let claude = AgentPaneAereCommand.menuCommands(for: .claude, besides: []).map(\.name)
        XCTAssertEqual(claude, ["clear", "resume", "model", "rename", "usage", "permissions", "status", "copy", "help", "exit", "login", "logout"])
        let codex = AgentPaneAereCommand.menuCommands(for: .codex, besides: CodexAppServerClient.builtinCommands).map(\.name)
        XCTAssertEqual(codex, ["new", "clear", "resume", "model", "permissions", "usage", "rename", "mention", "copy", "logout"])
        XCTAssertTrue(AgentPaneAereCommand.menuCommands(for: .opencode, besides: []).map(\.name).contains("sessions"))
        XCTAssertTrue(AgentPaneAereCommand.menuCommands(for: .antigravity, besides: []).map(\.name).contains("resume"))
        // The agent's own command wins on a clash.
        let sent = [AgentChatCommand(name: "status", description: "Claude's own")]
        XCTAssertFalse(AgentPaneAereCommand.menuCommands(for: .claude, besides: sent).map(\.name).contains("status"))
        XCTAssertNil(AgentPaneAereCommand.match("/status", kind: .claude, besides: sent))
        // An alias the agent didn't send is still Aere's (Claude Code sends /usage, not /cost).
        XCTAssertEqual(AgentPaneAereCommand.match("/cost", kind: .claude, besides: [AgentChatCommand(name: "usage", description: "")])?.action, .usage)
    }

    func testATypedCommandMatchesByNameOrAliasWithItsArgument() throws {
        let model = try XCTUnwrap(AgentPaneAereCommand.match("/model  gpt-deep ", kind: .codex, besides: []))
        XCTAssertEqual(model.action, .model)
        XCTAssertEqual(model.argument, "gpt-deep")
        XCTAssertEqual(AgentPaneAereCommand.match("/reset", kind: .claude, besides: [])?.action, .newChat, "Claude's alias")
        XCTAssertEqual(AgentPaneAereCommand.match("/quota", kind: .antigravity, besides: [])?.action, .usage, "Antigravity's alias")
        XCTAssertEqual(AgentPaneAereCommand.match("/status", kind: .antigravity, besides: [])?.action, .status, "Aere's, where the agent has none")
        XCTAssertEqual(AgentPaneAereCommand.match("/q", kind: .opencode, besides: [])?.action, .close)
        XCTAssertNil(AgentPaneAereCommand.match("/sessions", kind: .claude, besides: []), "not Claude Code's")
        XCTAssertNil(AgentPaneAereCommand.match("/theme", kind: .claude, besides: []), "terminal cosmetics aren't listed")
        XCTAssertNil(AgentPaneAereCommand.match("tell me about /model", kind: .codex, besides: []))
    }

    // MARK: Skill folders

    func testFrontMatterNamesAndDescribesASkill() {
        let meta = AgentPaneSkillWatch.frontMatter("---\nname: tidy-up\ndescription: >\n  Tidies the\n  README\n---\nBody")
        XCTAssertEqual(meta["name"], "tidy-up")
        XCTAssertEqual(meta["description"], "Tidies the README")
        XCTAssertEqual(AgentPaneSkillWatch.frontMatter("---\nname: \"quoted\"\n---")["name"], "quoted")
        XCTAssertEqual(AgentPaneSkillWatch.frontMatter("no front matter"), [:])
    }

    func testTheWatchNeverCoversTheHomeFolder() throws {
        let scratch = try makeScratch()
        let home = scratch.folder.appendingPathComponent("home", isDirectory: true)
        let app = home.appendingPathComponent("code/app", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".claude/skills"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let roots = AgentPaneSkillWatch.watchRoots(for: [
            home.appendingPathComponent(".claude/skills"),    // there: itself
            home.appendingPathComponent(".agents/skills"),    // not there, nor ~/.agents: left out (not the home folder)
            app.appendingPathComponent(".claude/skills"),     // not there: the chat's folder
        ], home: home)
        XCTAssertEqual(roots, [home.appendingPathComponent(".claude/skills").standardizedFileURL.path, app.standardizedFileURL.path])
        // Nor the folders macOS guards, nor the system's.
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        XCTAssertEqual(AgentPaneSkillWatch.watchRoots(for: [home.appendingPathComponent("Documents/.claude/skills"),
                                                           URL(fileURLWithPath: "/var/folders/.claude/skills")], home: home), [])
    }

    func testEachAgentWatchesTheFoldersItReadsSkillsFrom() throws {
        let scratch = try makeScratch()
        let home = scratch.folder.appendingPathComponent("someone", isDirectory: true).standardizedFileURL
        let folder = home.appendingPathComponent("code/app", isDirectory: true)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("code/.git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let claude = AgentPaneSkillWatch.folders(for: .claude, in: folder, home: home).map(\.path)
        XCTAssertTrue(claude.contains(home.path + "/code/app/.claude/skills"), "\(claude)")
        XCTAssertTrue(claude.contains(home.path + "/code/.claude/skills"), "the folders above, up to the repository's top: \(claude)")
        XCTAssertTrue(claude.contains(home.path + "/.claude/skills"), "\(claude)")
        // A folder in no repository is only itself (Aere's scratch folders in $TMPDIR): never /var/folders and up.
        let loose = scratch.folder.appendingPathComponent("loose", isDirectory: true)
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: true)
        XCTAssertEqual(AgentPaneSkillWatch.projectFolders(from: loose, home: home), [loose.standardizedFileURL])
        let agy = AgentPaneSkillWatch.folders(for: .antigravity, in: folder, home: home).map(\.path)
        XCTAssertTrue(agy.contains(home.path + "/code/app/.agents/skills"), "\(agy)")
        XCTAssertFalse(agy.contains { $0.contains(".claude") }, "Antigravity doesn't read Claude's")
        XCTAssertTrue(AgentPaneSkillWatch.folders(for: .opencode, in: folder, home: home).map(\.path).contains(home.path + "/code/app/.opencode/skills"))
        XCTAssertEqual(AgentPaneSkillWatch.folders(for: .codex, in: folder, home: home), [], "Codex says skills/changed itself")
        XCTAssertFalse(AgentPaneSkillWatch.runsNewSkillsAtOnce(.antigravity))
        XCTAssertTrue(AgentPaneSkillWatch.runsNewSkillsAtOnce(.opencode))
    }

    func testANewSkillOnDiskIsSeenAndOnlyItIsAdded() async throws {
        let scratch = try makeScratch()
        let skills = scratch.folder.appendingPathComponent(".claude/skills", isDirectory: true)
        func make(_ name: String, _ description: String) throws {
            let dir = skills.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: \(description)\n---\n".write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        try make("there-before", "Was there")
        var seen: [(name: String, description: String)] = []
        let watch = try XCTUnwrap(AgentPaneSkillWatch(folders: [skills]) { seen = $0 })
        defer { watch.stop() }
        try make("brand-new", "Made mid-chat")
        let found = await waitUntil(timeout: 5) { seen.map(\.name) == ["brand-new"] }
        XCTAssertTrue(found, "FSEvents saw it: \(seen)")
        XCTAssertEqual(seen.first?.description, "Made mid-chat")
    }
}
