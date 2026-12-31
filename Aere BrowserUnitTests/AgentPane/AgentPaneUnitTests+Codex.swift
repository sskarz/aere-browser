import AereAgentKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) `CodexAppServerClient` against the fake agent's `--codex` mode (a real child process
/// speaking the app-server's lines: no `"jsonrpc"` member, `thread/*`, `turn/*`, `item/*`).
extension AgentPaneUnitTests {
    func testCodexStreamsThoughtsToolsAndPlan() async throws {
        let scratch = try makeScratch()
        let (client, log, info) = try await startFake(codex: true, scratch: scratch)
        XCTAssertEqual(info.name, "Codex")
        XCTAssertEqual(info.version, "0.0.1")
        XCTAssertFalse(info.acceptsEmbeddedContext)

        let reason = try await ask(client, "stream")
        XCTAssertEqual(reason, .endTurn)
        XCTAssertEqual(log.chunks, ["Hello", ", ", "world"])
        let ended = await waitUntil { log.turnEnds == [.endTurn] }
        XCTAssertTrue(ended, "\(log.events)")

        try await ask(client, "think")
        // Each turn's events reach the log through the stream a moment after the prompt returns: wait for its end.
        _ = await waitUntil { log.turnEnds.count == 2 }
        XCTAssertEqual(log.thoughts, "Thinking hard.")

        try await ask(client, "tool")
        _ = await waitUntil { log.turnEnds.count == 3 }
        let started = try XCTUnwrap(log.toolCalls.first)
        XCTAssertEqual(started.id, "c1")
        XCTAssertEqual(started.title, "ls -la")
        XCTAssertEqual(started.kind, "execute")
        XCTAssertEqual(started.status, .inProgress)
        let finished = try XCTUnwrap(log.toolUpdates.first)
        XCTAssertEqual(finished.status, .completed)
        XCTAssertEqual(finished.output, "total 0")

        try await ask(client, "plan")
        _ = await waitUntil { log.turnEnds.count == 4 }
        let plan = try XCTUnwrap(log.plans.last)
        XCTAssertEqual(plan.map(\.content), ["Look", "Click", "Report"])
        XCTAssertEqual(plan.map(\.status), [.completed, .inProgress, .pending])
        await client.close()
    }

    /// Bug class (2026-12-29): what a helper wrote and thought stood in the chat as the agent's answer, and the turn ended when the
    /// first helper was done.
    func testOnlyTheStepsOfCodexsHelpersAreTold() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        let reason = try await ask(client, "byhelper")
        XCTAssertEqual(reason, .endTurn, "not the helper's end")
        let ended = await waitUntil { log.turnEnds == [.endTurn] }
        XCTAssertTrue(ended, "\(log.events)")
        XCTAssertEqual(log.text, "No valid coupon code.")
        XCTAssertEqual(log.thoughts, "")
        XCTAssertEqual(log.plans.count, 0)
        XCTAssertEqual(log.failures, [])
        if case .turnEnded = log.events.last(where: { if case .usage = $0 { false } else { true } }) {} else { XCTFail("the end comes last: \(log.events)") }
        XCTAssertEqual((log.toolCalls + log.toolUpdates).map(\.id), ["h1", "h1"])
        XCTAssertTrue((log.toolCalls + log.toolUpdates).allSatisfy(\.isByHelper))
        XCTAssertEqual(log.toolUpdates.last?.status, .completed)
        try await ask(client, "tool")
        _ = await waitUntil { log.turnEnds.count == 2 }
        XCTAssertEqual(log.toolUpdates.last?.isByHelper, false, "its own step")
        await client.close()
    }

    /// Bug class (2026-12-27): Codex went on, but never said that a command ended: its step spun until the turn's end.
    func testACommandThatNeverSaysItEndedIsEndedWhenCodexNoLongerRunsIt() async throws {
        let scratch = try makeScratch()
        let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, scratch: scratch), commandCheckDelays: [0.05])
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil))
        let turn = Task { try await client.prompt([.text("noend")]) }
        let asked = await waitUntil { log.permissions.count == 1 }
        XCTAssertTrue(asked)
        let ended = await waitUntil { log.toolUpdates.count == 2 }
        XCTAssertTrue(ended, "\(log.toolUpdates)")
        XCTAssertEqual(Set(log.toolUpdates.map(\.id)), ["a", "b"])
        XCTAssertEqual(log.toolUpdates.map(\.status), [.completed, .completed])
        XCTAssertTrue(log.toolUpdates.allSatisfy { $0.title.contains("run") }, "the step keeps its command")
        let waited = await waitUntil { log.text.contains("waited") }
        XCTAssertTrue(waited, log.text)
        XCTAssertEqual(log.toolUpdates.count, 2, "one still runs, one is a helper agent's and runs too, and one waits for the person: they go on")
        await client.respond(to: try XCTUnwrap(log.permissions.first).id, with: .selected(optionID: "decline"))
        _ = try await turn.value
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertEqual(log.toolUpdates.suffix(2).map(\.id), ["c", "d"], "what Codex says itself stands")
        XCTAssertEqual(log.toolUpdates.suffix(2).map(\.status), [.failed, .failed])
        await client.close()
    }

    /// An older Codex can't say what runs: its steps wait for its word, and it isn't asked again and again.
    func testACodexThatCantSayWhatRunsIsLeftAlone() async throws {
        let scratch = try makeScratch()
        let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, scratch: scratch), commandCheckDelays: [0.05])
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil))
        let turn = Task { try await client.prompt([.text("noend oldcodex")]) }
        _ = await waitUntil { log.permissions.count == 1 }
        let waited = await waitUntil { log.text.contains("waited") }
        XCTAssertTrue(waited, log.text)
        XCTAssertEqual(log.toolUpdates, [])
        await client.respond(to: try XCTUnwrap(log.permissions.first).id, with: .selected(optionID: "decline"))
        _ = try await turn.value
        let said = await waitUntil { log.text.hasSuffix("lists: 1") }
        XCTAssertTrue(said, log.text)
        await client.close()
    }

    /// The plan of Codex's Plan mode is an item of its own, in no message.
    func testCodexsFinishedPlanIsPartOfTheAnswer() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        try await ask(client, "finalplan")
        _ = await waitUntil { log.turnEnds.count == 1 }
        XCTAssertEqual(log.chunks, ["Here it is.", "# Add hello.txt\n\n1. Create it"])
        let plan = try XCTUnwrap(log.events.firstIndex(of: .messageChunk("# Add hello.txt\n\n1. Create it")))
        XCTAssertEqual([log.events[plan - 1], log.events[plan + 1]], [.messageEnded, .messageEnded], "a message of its own")
        await client.close()
    }

    func testCodexApprovalsBecomePermissionRequests() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        for (answer, expected) in [(AgentChatPermissionAnswer.selected(optionID: "accept"), "permission: accept"),
                                   (.selected(optionID: "acceptForSession"), "permission: acceptForSession"),
                                   (.selected(optionID: "decline"), "permission: decline"),
                                   (.cancelled, "permission: cancel")] {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("permission")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertEqual(request.toolCall.title, "rm x")
            XCTAssertEqual(request.options.map(\.id), ["accept", "acceptForSession", "decline"])
            XCTAssertEqual(request.options.map(\.kind), ["allow_once", "allow_always", "reject_once"])
            await client.respond(to: request.id, with: answer)
            _ = try await turn.value
            let reported = await waitUntil { log.text.contains(expected) }
            XCTAssertTrue(reported, "\(expected) in \(log.text)")
        }
        // An MCP approval (elicitation) is the same card.
        let turn = Task { try await client.prompt([.text("elicit")]) }
        let asked = await waitUntil { log.permissions.count == 5 }
        XCTAssertTrue(asked)
        let request = try XCTUnwrap(log.permissions.last)
        XCTAssertEqual(request.toolCall.title, "Allow aere to run tabs?")
        XCTAssertEqual(request.toolCall.id, "m7", "the step it asks about")
        XCTAssertEqual(request.options.map(\.id), ["accept", "decline"])
        await client.respond(to: request.id, with: .selected(optionID: "accept"))
        _ = try await turn.value
        let reported = await waitUntil { log.text.contains("elicitation: accept") }
        XCTAssertTrue(reported, log.text)
        // What the person said no to is no failure.
        try await ask(client, "notallowed")
        func isDeclined() -> Bool {
            log.events.compactMap { event -> AgentChatToolCall? in
                switch event {
                case .toolCall(let call), .toolCallUpdate(let call): call.id == "c3" ? call : nil
                default: nil
                }
            }.last?.wasRefused == true
        }
        // (The step's last word can land just after the prompt's answer.)
        _ = await waitUntil { isDeclined() }
        XCTAssertTrue(isDeclined())
        await client.close()
    }

    func testCodexCancelInterruptsTheTurn() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        let turn = Task { try await client.prompt([.text("cancel")]) }
        let waiting = await waitUntil { log.text == "waiting" }
        XCTAssertTrue(waiting)
        await client.cancel()
        let reason = try await turn.value
        XCTAssertEqual(reason, .cancelled)
        // The turn's end note can land just after the prompt's answer: wait for it, as the other tests here do.
        _ = await waitUntil { log.turnEnds == [.cancelled] }
        XCTAssertEqual(log.turnEnds, [.cancelled])
        await client.close()
    }

    func testCodexFailedTurnThrowsAndSignedOutIsMapped() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(codex: true, scratch: scratch)
        do {
            _ = try await client.prompt([.text("failed")])
            XCTFail("a failed turn throws")
        } catch let error as AgentChatError {
            XCTAssertEqual(error, .agentError("the model said no"), "the agent's own error, shown as it said it")
        }
        // Codex's error event carries the same words as the failed turn, so the pane can show it once.
        _ = await waitUntil { log.events.contains { if case .failed = $0 { true } else { false } } }
        let failures = log.events.compactMap { event -> String? in if case .failed(let why) = event { why } else { nil } }
        XCTAssertEqual(failures, ["the model said no"])
        await client.close()

        let signedOut = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--auth-required"], scratch: scratch))
        do {
            _ = try await signedOut.start()
            XCTFail("no account is not signed in")
        } catch let error as AgentChatError {
            guard case .notSignedIn = error else { return XCTFail("\(error)") }
        }
        await signedOut.close()
    }

    /// Aere's MCP server reaches codex through the thread's own config (over the pipe): the key is never in argv.
    func testCodexThreadConfigCarriesTheMCPServerAndLimits() async throws {
        let scratch = try makeScratch()
        let key = "aere_" + String(repeating: "k", count: 43)
        let mcp = AgentChatMCPServer(command: "/Applications/Aere.app/Contents/Helpers/aere", environment: ["AERE_CLIENT_TOKEN": key, "AERE_SOCKET": "/tmp/x.sock"])
        let launch = try fakeLaunch(codex: true, ["--pidfile", scratch.path("c.pid")], scratch: scratch)
        XCTAssertFalse(launch.arguments.joined(separator: " ").contains(key), "the key isn't on the command line")

        func config(folder: URL?) async throws -> [String: Any] {
            let client = CodexAppServerClient(launch: launch, projectFolder: folder)
            let log = AgentChatLog(client)
            _ = try await client.start()
            _ = try await client.newSession(AgentChatSessionOptions(mcpServer: mcp, projectFolder: folder, model: "gpt-6-luna"))
            // The key is in the process's argv? ps shows only what launch.arguments said.
            let pid = try XCTUnwrap(scratch.pid("c.pid"))
            let ps = Process()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-o", "command=", "-p", String(pid)]
            let out = Pipe()
            ps.standardOutput = out
            try ps.run()
            ps.waitUntilExit()
            let command = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            XCTAssertFalse(command.contains(key), "ps doesn't show the key")
            try await ask(client, "caps")
            let seen = await waitUntil { log.text.contains("config: ") }
            XCTAssertTrue(seen)
            let json = try XCTUnwrap(log.text.components(separatedBy: "config: ").last)
            await client.close()
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }

        let without = try await config(folder: nil)
        // Aere doesn't set how Codex behaves: its own config decides approvals, sandbox and history.
        for key in ["approvalPolicy", "sandbox", "ephemeral", "baseInstructions", "developerInstructions"] {
            XCTAssertNil(without[key], "\(key) is left to the person's Codex config")
        }
        XCTAssertEqual(without["model"] as? String, "gpt-6-luna")
        let server = try XCTUnwrap(((without["config"] as? [String: Any])?["mcp_servers"] as? [String: Any])?["aere"] as? [String: Any])
        XCTAssertEqual(server["command"] as? String, mcp.command)
        XCTAssertEqual(server["args"] as? [String], ["mcp"])
        XCTAssertEqual((server["env"] as? [String: String])?["AERE_CLIENT_TOKEN"], key)

        let folder = scratch.folder.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let with = try await config(folder: folder)
        XCTAssertNil(with["sandbox"])
        XCTAssertEqual(with["cwd"] as? String, folder.path)
    }

    /// (Sanskar's pick, Codex project chats only) A role note goes in as Codex's developer instructions, before the
    /// person's own from config.toml (which a thread's developerInstructions would otherwise replace). Without a note, or
    /// when the config can't be read, Aere sends none.
    func testCodexRoleNoteComesBeforeThePersonsOwnInstructions() async throws {
        let scratch = try makeScratch()
        let mcp = AgentChatMCPServer(command: "/Applications/Aere.app/Contents/Helpers/aere", environment: [:])

        let store = scratch.path("threads.json")
        var lastThread = ""

        func developerInstructions(_ extra: [String], note: String?, resume: Bool = false) async throws -> Any? {
            let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--sessions", store] + extra, scratch: scratch))
            let log = AgentChatLog(client)
            _ = try await client.start()
            var options = AgentChatSessionOptions(mcpServer: mcp)
            options.roleNote = note
            if resume {
                _ = try await client.loadSession(lastThread, cwd: nil, options: options)
            } else {
                lastThread = try await client.newSession(options)
            }
            try await ask(client, "caps")
            let seen = await waitUntil { log.text.contains("config: ") }
            XCTAssertTrue(seen)
            let json = try XCTUnwrap(log.text.components(separatedBy: "config: ").last)
            await client.close()
            let params = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return params["developerInstructions"]
        }

        let note = "You are the coordinator of an Aere project."
        let both = try await developerInstructions(["--dev-instructions", "Answer in French."], note: note)
        XCTAssertEqual(both as? String, note + "\n\nAnswer in French.", "the person's own instructions stay, after the note")
        // Another rule and no replayed turns, so only the resume's own params can match.
        let resumed = try await developerInstructions(["--no-turns", "--dev-instructions", "Answer in German."], note: note, resume: true)
        XCTAssertEqual(resumed as? String, note + "\n\nAnswer in German.", "a reopened chat gets the note too")
        let alone = try await developerInstructions([], note: note)
        XCTAssertEqual(alone as? String, note)
        let unreadable = try await developerInstructions(["--no-config-read", "--dev-instructions", "Answer in French."], note: note)
        XCTAssertNil(unreadable, "no note rather than dropping the person's own instructions")
        let none = try await developerInstructions(["--dev-instructions", "Answer in French."], note: nil)
        XCTAssertNil(none, "outside a project Aere leaves Codex's instructions alone")
    }

    /// (Agents on other machines, 2026-12-30) Codex keeps the instructions a chat began with, so what is new goes into the chat itself: as a
    /// developer's words, without a turn, and not as the person's.
    func testCodexIsToldSomethingBesideAMessage() async throws {
        let scratch = try makeScratch()
        let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, [], scratch: scratch))
        let log = AgentChatLog(client)
        _ = try await client.start()
        do {
            try await client.tell("Too early.")
            XCTFail("there is no chat yet")
        } catch {}
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/x/aere", environment: [:])))
        try await client.tell("There is another Mac.")
        XCTAssertEqual(log.text, "", "no turn")
        try await ask(client, "told")
        let seen = await waitUntil { log.text.contains("told: ") }
        XCTAssertTrue(seen)
        let json = try XCTUnwrap(log.text.components(separatedBy: "told: ").last)
        // Shortened, it says that this is gone.
        try await ask(client, "/compact")
        let isSaid = await waitUntil { log.events.contains(.forgotWhatItWasTold(hasInstructions: true)) }
        XCTAssertTrue(isSaid)
        await client.close()
        let items = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(items.map { $0["role"] as? String }, ["developer"])
        XCTAssertEqual((items.first?["content"] as? [[String: String]])?.first, ["type": "input_text", "text": "There is another Mac."])
    }

    /// (Project instructions, 2026-12-22) What the person wrote for the project is sent word for word, between Aere's note and
    /// their own from config.toml; a server that is off in the project is turned off for the thread only when their
    /// settings name it (Codex refuses the thread otherwise).
    func testCodexIsGivenAProjectsInstructionsAndTheServersItGoesWithout() async throws {
        let scratch = try makeScratch()
        let store = scratch.path("threads.json"), words = "Answer in  English.\n\nNo emoji.\n"
        var thread = ""

        func params(_ extra: [String], note: String? = nil, instructions: String? = nil, hidden: AgentChatLeftOut = .init(),
                    resume: Bool = false) async throws -> ([String: Any], [String]) {
            let client = CodexAppServerClient(launch: try fakeLaunch(codex: true, ["--sessions", store] + extra, scratch: scratch))
            let log = AgentChatLog(client)
            let info = try await client.start()
            XCTAssertTrue(info.acceptsInstructions)
            var options = AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/x/aere", environment: [:]))
            options.roleNote = note
            options.projectInstructions = instructions
            options.leftOut = hidden
            if resume { _ = try await client.loadSession(thread, cwd: nil, options: options) } else { thread = try await client.newSession(options) }
            try await ask(client, "caps")
            let seen = await waitUntil { log.text.contains("config: ") }
            XCTAssertTrue(seen)
            let json = try XCTUnwrap(log.text.components(separatedBy: "config: ").last)
            await client.close()
            return (try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]), log.notices)
        }
        func servers(_ params: [String: Any]) -> [String: Any]? { (params["config"] as? [String: Any])?["mcp_servers"] as? [String: Any] }

        var (sent, notices) = try await params(["--dev-instructions", "Use tabs."], note: "Note.", instructions: words)
        XCTAssertEqual(sent["developerInstructions"] as? String, "Note.\n\n" + words + "\n\nUse tabs.")
        XCTAssertEqual(servers(sent)?.keys.sorted(), ["aere"])
        XCTAssertEqual(notices, [])
        (sent, _) = try await params(["--no-turns"], instructions: words, resume: true)
        XCTAssertEqual(sent["developerInstructions"] as? String, words, "a chat that wakes has them too, unchanged")

        (sent, notices) = try await params(["--own-servers", "github,notes", "--own-plugins", "docs@market", "--own-skill-off", "/s/old/SKILL.md"],
                                             hidden: .init(servers: ["github", "gone"], plugins: ["docs@market", "gone@market"], skills: ["/s/tidy/SKILL.md"], apps: ["drive"]))
        XCTAssertNil(sent["developerInstructions"])
        XCTAssertEqual(servers(sent)?.keys.sorted(), ["aere", "github"])
        XCTAssertEqual((servers(sent)?["github"] as? [String: Any])?["enabled"] as? Bool, false)
        XCTAssertNotNil((servers(sent)?["aere"] as? [String: Any])?["command"])
        let config = sent["config"] as? [String: Any], off = ["enabled": false]
        XCTAssertEqual(config?["plugins"] as? [String: [String: Bool]], ["docs@market": off], "only what is there")
        XCTAssertEqual(config?["apps"] as? [String: [String: Bool]], ["drive": off])
        let skills = (config?["skills"] as? [String: Any])?["config"] as? [[String: Any]]
        XCTAssertEqual(skills?.map { $0["path"] as? String }, ["/s/old/SKILL.md", "/s/tidy/SKILL.md"], "what is off everywhere stays off")
        XCTAssertEqual(skills?.map { $0["enabled"] as? Bool }, [false, false])
        XCTAssertEqual(notices, [])

        (sent, notices) = try await params(["--no-config-read"], instructions: words, hidden: .init(servers: ["github"]))
        XCTAssertNil(sent["developerInstructions"], "never in place of the person's own")
        XCTAssertEqual(servers(sent)?.keys.sorted(), ["aere"])
        XCTAssertEqual(notices, Array(CodexAppServerClient.kitNotices.suffix(2)))
    }

    func testCodexProcessIsGoneAfterClose() async throws {
        let scratch = try makeScratch()
        let launch = try fakeLaunch(codex: true, ["--pidfile", scratch.path("x.pid")], scratch: scratch)
        let client = CodexAppServerClient(launch: launch)
        let log = AgentChatLog(client)
        _ = try await client.start()
        let pid = try XCTUnwrap(scratch.pid("x.pid"))
        await client.close()
        XCTAssertNotEqual(kill(pid, 0), 0)
        let finished = await waitUntil { log.finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(log.exits.count, 1)
    }

    /// (Finding 1) Pressing Stop when only an unsolicited Codex goal turn (`ownTurnID`) runs must send `turn/interrupt`
    /// with that goal turn's ID even when `activeTurn` is nil.
    func testCodexCancelInterruptsUnsolicitedGoalTurn() async throws {
        let scratch = try makeScratch()
        let scriptPath = scratch.path("goal-codex.py")
        let interruptsPath = scratch.path("interrupts.jsonl")
        let script = """
        import json, sys

        interrupts_path = sys.argv[1]
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for raw in sys.stdin:
            msg = json.loads(raw)
            mid = msg.get("id")
            method = msg.get("method")
            params = msg.get("params") or {}
            if method == "initialize":
                send({"id": mid, "result": {"userAgent": "fake"}})
            elif method == "initialized":
                pass
            elif method == "account/read":
                send({"id": mid, "result": {"account": {"type": "chatgpt"}}})
            elif method == "thread/start":
                send({"id": mid, "result": {"thread": {"id": "thr-1"}}})
            elif method == "turn/interrupt":
                with open(interrupts_path, "a") as f:
                    f.write(json.dumps(params) + "\\n")
                send({"id": mid, "result": {}})
                send({"method": "turn/completed", "params": {"threadId": "thr-1", "turn": {"id": "goal-1", "status": "interrupted"}}})
            elif method == "model/list":
                send({"id": mid, "result": {"data": []}})
            elif method == "skills/list":
                send({"id": mid, "result": {"data": []}})
                send({"method": "turn/started", "params": {"threadId": "thr-1", "turn": {"id": "goal-1"}}})
            elif mid is not None:
                send({"id": mid, "result": {}})
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: scriptPath))
        let launch = AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                     arguments: [scriptPath, interruptsPath],
                                     environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path],
                                     workingDirectory: scratch.folder)
        let client = CodexAppServerClient(launch: launch)
        var backgroundStates: [(Int, Bool)] = []
        let log = Task {
            for await event in client.events {
                if case .background(let tasks, let inTurn) = event {
                    backgroundStates.append((tasks, inTurn))
                }
            }
        }
        defer { log.cancel() }
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(
            mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]),
            projectFolder: nil))
        let startedGoal = await waitUntil {
            backgroundStates.contains { $0 == (0, true) }
        }
        XCTAssertTrue(startedGoal, "expected unsolicited goal turn to emit .background(0, true)")

        await client.cancel()

        let interrupted = await waitUntil {
            guard let text = try? String(contentsOfFile: interruptsPath, encoding: .utf8) else { return false }
            return text.contains("\"goal-1\"")
        }
        XCTAssertTrue(interrupted, "CodexAppServerClient.cancel() must interrupt ownTurnID goal-1 when activeTurn is nil")
        let cleared = await waitUntil {
            backgroundStates.last.map { $0 == (0, false) } ?? false
        }
        XCTAssertTrue(cleared, "goal turn completion must clear background state")
        await client.close()
    }

    /// (PR 548 re-review #1) A helper thread starting or completing while an unsolicited parent goal turn runs must not
    /// overwrite `ownTurnID` or clear background state; Stop must still interrupt `"goal-1"` (never `"helper-1"`).
    func testCodexHelperStartAndCompletionDoNotReplaceGoalInterruptTarget() async throws {
        let scratch = try makeScratch()
        let scriptPath = scratch.path("goal-helper-codex.py")
        let interruptsPath = scratch.path("interrupts.jsonl")
        let script = """
        import json, sys

        interrupts_path = sys.argv[1]
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        for raw in sys.stdin:
            msg = json.loads(raw)
            mid = msg.get("id")
            method = msg.get("method")
            params = msg.get("params") or {}
            if method == "initialize":
                send({"id": mid, "result": {"userAgent": "fake"}})
            elif method == "initialized":
                pass
            elif method == "account/read":
                send({"id": mid, "result": {"account": {"type": "chatgpt"}}})
            elif method == "thread/start":
                send({"id": mid, "result": {"thread": {"id": "thr-1"}}})
            elif method == "turn/interrupt":
                with open(interrupts_path, "a") as f:
                    f.write(json.dumps(params) + "\\n")
                send({"id": mid, "result": {}})
                if params.get("turnId") == "goal-1":
                    send({"method": "turn/completed", "params": {"threadId": "thr-1", "turn": {"id": "goal-1", "status": "interrupted"}}})
            elif method == "model/list":
                send({"id": mid, "result": {"data": []}})
            elif method == "skills/list":
                send({"id": mid, "result": {"data": []}})
                send({"method": "turn/started", "params": {"threadId": "thr-1", "turn": {"id": "goal-1"}}})
                send({"method": "turn/started", "params": {"threadId": "thr-helper", "turn": {"id": "helper-1"}}})
                send({"method": "turn/completed", "params": {"threadId": "thr-helper", "turn": {"id": "helper-1", "status": "completed"}}})
            elif mid is not None:
                send({"id": mid, "result": {}})
        """
        try Data(script.utf8).write(to: URL(fileURLWithPath: scriptPath))
        let launch = AgentChatLaunch(protocolKind: .codexAppServer, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                     arguments: [scriptPath, interruptsPath],
                                     environment: ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path],
                                     workingDirectory: scratch.folder)
        let client = CodexAppServerClient(launch: launch)
        var backgroundStates: [(Int, Bool)] = []
        let log = Task {
            for await event in client.events {
                if case .background(let tasks, let inTurn) = event {
                    backgroundStates.append((tasks, inTurn))
                }
            }
        }
        defer { log.cancel() }
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(
            mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]),
            projectFolder: nil))
        let startedGoal = await waitUntil {
            backgroundStates.contains { $0 == (0, true) }
        }
        XCTAssertTrue(startedGoal)
        // Allow helper turn/started and turn/completed notifications to be processed.
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(backgroundStates.last.map { $0 == (0, true) }, true,
                       "helper completion must not clear parent goal background state: \(backgroundStates)")

        await client.cancel()

        let interrupted = await waitUntil {
            guard let text = try? String(contentsOfFile: interruptsPath, encoding: .utf8) else { return false }
            return text.contains("\"goal-1\"")
        }
        XCTAssertTrue(interrupted, "cancel() must still interrupt goal-1 after helper start/completion")
        let interruptsText = (try? String(contentsOfFile: interruptsPath, encoding: .utf8)) ?? ""
        XCTAssertFalse(interruptsText.contains("\"helper-1\""), "cancel() must never interrupt helper turn ID on parent thread")
        let cleared = await waitUntil {
            backgroundStates.last.map { $0 == (0, false) } ?? false
        }
        XCTAssertTrue(cleared)
        await client.close()
    }
}
