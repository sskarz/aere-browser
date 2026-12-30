import AereAgentKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 5, acp-client) `ACPClient` against the fake agent script as a REAL child process: JSON-RPC lines over
/// pipes, its own process group, real timing. Nothing here replaces the client or the transport with an in-process fake.
extension AgentPaneUnitTests {
    // MARK: Streaming

    func testACPStreamsMessageChunksInOrder() async throws {
        let scratch = try makeScratch()
        let (client, log, info) = try await startFake(scratch: scratch)
        XCTAssertEqual(info.name, "Fake ACP Agent")
        XCTAssertEqual(info.version, "0.1")
        XCTAssertTrue(info.acceptsEmbeddedContext)
        XCTAssertFalse(info.acceptsImages)
        let reason = try await ask(client, "stream please")
        XCTAssertEqual(reason, .endTurn)
        let arrived = await waitUntil { log.turnEnds == [.endTurn] }
        XCTAssertTrue(arrived, "\(log.events)")
        XCTAssertEqual(log.chunks, ["Hello", ", ", "world"], "chunks arrive one by one and in order")
        // The last chunk is handled before the turn's end (updates and the answer travel one ordered stream).
        let lastChunk = log.events.lastIndex { if case .messageChunk = $0 { true } else { false } }
        let end = log.events.firstIndex { if case .turnEnded = $0 { true } else { false } }
        XCTAssertNotNil(lastChunk)
        XCTAssertLessThan(try XCTUnwrap(lastChunk), try XCTUnwrap(end))
        await client.close()
    }

    /// (2026-12-25) The agent's own name for the chat; the session's other facts, and an empty title, name nothing.
    func testACPAgentsNameTheirChats() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "nametitle")
        _ = await waitUntil { log.text == "named" }
        XCTAssertEqual(log.events.compactMap { if case .title(let title) = $0 { title } else { nil } }, ["Fix the export button"])
        await client.close()
    }

    func testACPThoughtsToolCallsAndPlan() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)

        try await ask(client, "think")
        _ = await waitUntil { log.text == "Done thinking" }
        XCTAssertEqual(log.thoughts, "Thinking hard.")

        try await ask(client, "tool")
        _ = await waitUntil { log.text.hasSuffix("tool done") }
        let first = try XCTUnwrap(log.toolCalls.first)
        XCTAssertEqual(first.id, "t1")
        XCTAssertEqual(first.title, "Read file")
        XCTAssertEqual(first.kind, "read")
        XCTAssertEqual(first.status, .pending)
        XCTAssertEqual(first.detail, "{\"path\":\"a.txt\"}")
        let updates = log.toolUpdates
        XCTAssertEqual(updates.map(\.status), [.inProgress, .completed])
        XCTAssertEqual(updates.map(\.id), ["t1", "t1"])
        XCTAssertEqual(updates.last?.title, "Read file", "an update keeps what an earlier message said")
        XCTAssertEqual(updates.last?.output, "file text")
        XCTAssertEqual(updates.last?.detail, "{\"path\":\"a.txt\"}")

        try await ask(client, "plan")
        _ = await waitUntil { !log.plans.isEmpty }
        let plan = try XCTUnwrap(log.plans.last)
        XCTAssertEqual(plan.map(\.content), ["Look at the page", "Click the button", "Report"])
        XCTAssertEqual(plan.map(\.status), [.completed, .inProgress, .pending])
        XCTAssertEqual(plan.map(\.priority), ["high", "medium", "low"])
        await client.close()
    }

    // MARK: Plans to approve

    /// Claude Code's plan stands in its question, longer than any other input Aere keeps: approved unread is the bug.
    func testAPlanToApproveArrivesWhole() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        for (option, status) in [("default", AgentChatToolStatus.completed), ("reject", .failed)] {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("approveplan long")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked)
            let request = try XCTUnwrap(log.permissions.last)
            let plan = try XCTUnwrap(request.toolCall.plan)
            XCTAssertTrue(plan.hasPrefix("# Plan: Add hello.txt\n"), plan)
            XCTAssertTrue(plan.hasSuffix("The last line."), "all of it")
            XCTAssertGreaterThan(plan.utf8.count, 4096)
            XCTAssertEqual(request.toolCall.detail, #"{"planFilePath":"/tmp/plans/hello.md"}"#, "the rest of what it sends")
            XCTAssertNil(request.toolCall.output, "not a second time")
            XCTAssertEqual(request.options.map(\.name), ["Yes, manually approve edits", "Yes, and use auto mode", "No, keep planning"])
            await client.respond(to: request.id, with: .selected(optionID: option))
            _ = try await turn.value
            _ = await waitUntil { log.text.hasSuffix("plan: \(option)") }
            let last = try XCTUnwrap(log.toolUpdates.last)
            XCTAssertEqual(last.status, status)
            XCTAssertEqual(last.plan, plan, "the answer's words don't take its place")
            XCTAssertEqual(last.output, "answered \(option)")
        }
        await client.close()
    }

    func testAPlanTooLongToShowCanOnlyBeRefused() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        let turn = Task { try await client.prompt([.text("approveplan huge")]) }
        let asked = await waitUntil { !log.permissions.isEmpty }
        XCTAssertTrue(asked)
        let request = try XCTUnwrap(log.permissions.last)
        XCTAssertTrue(request.toolCall.plan?.hasSuffix("Ask for a shorter plan.**") == true)
        XCTAssertEqual(request.options.map(\.kind), ["reject_once"])
        await client.respond(to: request.id, with: .selected(optionID: "reject"))
        _ = try await turn.value
        await client.close()
    }

    /// Antigravity asks for no permission: it writes the plan into a file and its answer only links there.
    func testAPlanWrittenIntoAFileIsPartOfTheAnswer() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "writeplan")
        _ = await waitUntil { log.text.hasSuffix("approve the plan.") }
        XCTAssertEqual(log.chunks, ["## Add hello.txt\n\n1. Create it with a **single** line.", "The plan is re", "ady. ", "Reply to approve the plan."],
                       "once, not inside a sentence, and none of its other files")
        // The same id again, in another turn, is another plan.
        try await ask(client, "writeplan")
        _ = await waitUntil { log.chunks.count == 8 }
        XCTAssertEqual(log.chunks.filter { $0.hasPrefix("## Add") }.count, 2)
        XCTAssertTrue(log.permissions.isEmpty)
        // Changed after the person's word: the whole new plan, once, behind the answer.
        try await ask(client, "changeplan")
        _ = await waitUntil { log.turnEnds.count == 3 }
        XCTAssertEqual(Array(log.chunks.dropFirst(8)), ["Changed, ", "and ", "ready.", "## Add hello.txt\n\n1. Create it with three lines\n2. Read it back"])
        // Also when the turn then fails.
        do {
            try await ask(client, "changeplan broken")
            XCTFail("the turn fails")
        } catch {}
        _ = await waitUntil { log.chunks.count == 16 }
        XCTAssertEqual(log.chunks.last, "## Add hello.txt\n\n1. Create it with three lines\n2. Read it back")
        await client.close()
    }

    // MARK: Permissions and cancel

    func testACPPermissionAllowRejectAndCancelledAnswers() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        for (answer, expected) in [(AgentChatPermissionAnswer.selected(optionID: "allow"), "permission: allow"),
                                   (.selected(optionID: "reject"), "permission: reject"),
                                   (.cancelled, "permission: cancelled"),
                                   (.selected(optionID: "not-an-option"), "permission: cancelled")] {
            let before = log.permissions.count
            let turn = Task { try await client.prompt([.text("permission")]) }
            let asked = await waitUntil { log.permissions.count == before + 1 }
            XCTAssertTrue(asked, "the request arrives as an event while the turn is still running")
            let request = try XCTUnwrap(log.permissions.last)
            XCTAssertEqual(request.toolCall.title, "Run rm")
            XCTAssertEqual(request.toolCall.kind, "execute")
            XCTAssertEqual(request.options.map(\.id), ["allow", "reject"])
            XCTAssertEqual(request.options.map(\.kind), ["allow_once", "reject_once"])
            await client.respond(to: request.id, with: answer)
            await client.respond(to: request.id, with: .selected(optionID: "allow"))  // a second answer is ignored
            _ = try await turn.value
            let reported = await waitUntil { log.text.contains(expected) }
            XCTAssertTrue(reported, "\(expected) in \(log.text)")
        }
        await client.close()
    }

    func testACPCancelEndsTheTurnAndAnswersWaitingPermissions() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        let turn = Task { try await client.prompt([.text("cancel")]) }
        let ok1 = await waitUntil { log.text == "waiting" }
        XCTAssertTrue(ok1)
        await client.cancel()
        let reason = try await turn.value
        XCTAssertEqual(reason, .cancelled)
        let ok2 = await waitUntil { log.turnEnds == [.cancelled] }
        XCTAssertTrue(ok2)

        // A permission still waiting when the person cancels is answered "cancelled" for them.
        let pending = Task { try await client.prompt([.text("permission")]) }
        let ok3 = await waitUntil { log.permissions.count == 1 }
        XCTAssertTrue(ok3)
        await client.cancel()
        _ = try await pending.value
        let ok4 = await waitUntil { log.text.contains("permission: cancelled") }
        XCTAssertTrue(ok4, log.text)
        await client.close()
    }

    // MARK: File access (off unless a project folder is picked)

    func testACPFileCapabilitiesAreOffWithoutAProjectFolder() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "caps")
        let ok5 = await waitUntil { log.text.contains("caps:") }
        XCTAssertTrue(ok5, log.text)
        let caps = try capabilities(from: log.text)
        XCTAssertEqual(caps["terminal"] as? Bool, false)
        XCTAssertNil(caps["fs"], "no file-system capability is offered without a folder: \(caps)")
        // An agent that asks anyway is refused.
        try await ask(client, "fsread:\(scratch.path("x.txt"))")
        let ok6 = await waitUntil { log.text.contains("fsread error: File access isn't enabled") }
        XCTAssertTrue(ok6, log.text)
        await client.close()
    }

    func testACPFileAccessIsConfinedToTheProjectFolder() async throws {
        let scratch = try makeScratch()
        let project = scratch.folder.appendingPathComponent("project", isDirectory: true)
        let outside = scratch.folder.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try "inside text\nline two\nline three".write(to: project.appendingPathComponent("in.txt"), atomically: true, encoding: .utf8)
        try "secret".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("link.txt"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("linkdir"), withDestinationURL: outside)

        let (client, log, _) = try await startFake(scratch: scratch, folder: project)
        try await ask(client, "caps")
        let ok7 = await waitUntil { log.text.contains("caps:") }
        XCTAssertTrue(ok7)
        let caps = try capabilities(from: log.text)
        let fs = try XCTUnwrap(caps["fs"] as? [String: Any])
        XCTAssertEqual(fs["readTextFile"] as? Bool, true)
        XCTAssertEqual(fs["writeTextFile"] as? Bool, true)
        XCTAssertEqual(caps["terminal"] as? Bool, false, "terminal stays off even with a folder")

        func expect(_ prompt: String, _ fragment: String, file: StaticString = #filePath, line: UInt = #line) async throws {
            let before = log.text.count
            try await ask(client, prompt)
            let seen = await waitUntil { log.text.dropFirst(before).contains(fragment) }
            XCTAssertTrue(seen, "\(prompt) → \(log.text.dropFirst(before))", file: file, line: line)
        }
        try await expect("fsread:\(project.path)/in.txt", "fsread ok: inside text\nline two\nline three")
        try await expect("fsread:\(outside.path)/secret.txt", "outside the project folder")
        try await expect("fsread:\(project.path)/link.txt", "outside the project folder")
        try await expect("fsread:\(project.path)/linkdir/secret.txt", "outside the project folder")
        try await expect("fsread:\(project.path)/../outside/secret.txt", "outside the project folder")
        try await expect("fsread:/etc/hosts", "outside the project folder")
        try await expect("fsread:in.txt", "must be absolute")
        try await expect("fsread:\(project.path)/missing.txt", "doesn't exist")
        try await expect("fswrite:\(project.path)/out.txt", "fswrite ok")
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("out.txt"), encoding: .utf8), "hello from agent")
        try await expect("fswrite:\(outside.path)/evil.txt", "outside the project folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("evil.txt").path))
        try await expect("fswrite:\(project.path)/linkdir/evil.txt", "outside the project folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("evil.txt").path))
        try await expect("fswrite:\(project.path)/link.txt", "outside the project folder")
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("secret.txt"), encoding: .utf8), "secret", "a symlink doesn't carry a write out")
        await client.close()
    }

    func testFileSandboxCapsSizesAndKindsDirectly() throws {
        let scratch = try makeScratch()
        let sandbox = AgentChatFileSandbox(folder: scratch.folder)
        let big = String(repeating: "a", count: AgentChatFileSandbox.maxReadBytes + 1)
        try big.write(to: scratch.folder.appendingPathComponent("big.txt"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try sandbox.read(path: scratch.path("big.txt"), line: nil, limit: nil))
        XCTAssertThrowsError(try sandbox.write(path: scratch.path("big2.txt"), content: big))
        XCTAssertThrowsError(try sandbox.read(path: scratch.folder.path, line: nil, limit: nil), "a folder isn't a file")
        try "a\nb\nc\nd".write(to: scratch.folder.appendingPathComponent("lines.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try sandbox.read(path: scratch.path("lines.txt"), line: 2, limit: 2), "b\nc")
        // A prefix-sharing sibling folder is not inside the folder.
        let sibling = URL(fileURLWithPath: scratch.folder.path + "-sibling", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: sibling) }
        try "x".write(to: sibling.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try sandbox.read(path: sibling.appendingPathComponent("f.txt").path, line: nil, limit: nil))
    }

    private func capabilities(from text: String) throws -> [String: Any] {
        let json = try XCTUnwrap(text.components(separatedBy: "caps: ").last).components(separatedBy: "\n").first ?? ""
        let data = try XCTUnwrap(json.data(using: .utf8))
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Bad input, exits, sign-in

    func testACPMalformedAndOversizeLinesAreFailuresNotCrashes() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        try await ask(client, "malformed")
        let ok8 = await waitUntil { log.text.contains("after malformed") }
        XCTAssertTrue(ok8, "the chat goes on")
        XCTAssertGreaterThanOrEqual(log.failures.count, 2, "a non-JSON line and a JSON array are each one failure: \(log.failures)")
        XCTAssertTrue(log.failures.allSatisfy { !$0.contains("\n") })

        let before = log.failures.count
        try await ask(client, "bigline")
        let ok9 = await waitUntil(timeout: 20) { log.text.contains("after oversize") }
        XCTAssertTrue(ok9, "the line after a 9 MiB one still arrives")
        XCTAssertEqual(log.failures.count, before + 1)
        XCTAssertTrue(log.failures.last?.contains("8 MiB") == true, "\(log.failures)")
        try await ask(client, "stream")
        let ok10 = await waitUntil { log.text.hasSuffix("Hello, world") }
        XCTAssertTrue(ok10)
        await client.close()
    }

    func testACPAgentExitingMidTurnEndsTheChatCleanly() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        do {
            _ = try await client.prompt([.text("exit now")])
            XCTFail("the prompt can't succeed when the agent exits")
        } catch let error as AgentChatError {
            XCTAssertEqual(error, .closed)
        }
        let ok11 = await waitUntil { log.finished }
        XCTAssertTrue(ok11)
        XCTAssertEqual(log.exits.count, 1, ".exited arrives once: \(log.events)")
        XCTAssertEqual(log.exits.first ?? nil, 3)
        if case .exited = log.events.last {} else { XCTFail("exited is the last event: \(String(describing: log.events.last))") }
        await client.close()  // closing a finished chat is harmless
    }

    /// Bug class (2026-12-29): what a helper wrote and thought stood in the chat as the agent's answer. OpenCode and Claude Code
    /// send it in the agent's own session, each with a mark of its own.
    func testOnlyTheStepsOfAnAgentsHelpersAreTold() async throws {
        for agent in ["opencode", "claude"] {
            let (client, log, _) = try await startFake(scratch: try makeScratch())
            try await ask(client, "byhelper \(agent)")
            let ended = await waitUntil { log.turnEnds == [.endTurn] }
            XCTAssertTrue(ended, "\(agent): \(log.events)")
            XCTAssertEqual(log.text, "No valid coupon code. Found none.All done.", agent)
            let ends = log.events.indices.filter { log.events[$0] == .messageEnded }
            XCTAssertEqual(ends.count, 1, "\(agent): one message ends where the next begins")
            XCTAssertEqual(ends.first.map { log.events[$0 + 1] }, .messageChunk("All "), agent)
            XCTAssertEqual(log.thoughts, "", agent)
            XCTAssertEqual(log.plans.count, 0, agent)
            XCTAssertEqual((log.toolCalls + log.toolUpdates).map(\.id), ["h1", "h1"], agent)
            XCTAssertTrue((log.toolCalls + log.toolUpdates).allSatisfy(\.isByHelper), agent)
            try await ask(client, "tool")
            _ = await waitUntil { log.turnEnds.count == 2 }
            XCTAssertEqual(log.toolUpdates.last?.isByHelper, false, "\(agent): its own step")
            await client.close()
        }
    }

    /// (Background work) ACP ends the prompt while a command runs on: Claude Code's adapter says what still runs and when
    /// the agent follows up. Only that adapter is asked for it.
    func testACPClaudeSaysWhatStillRunsInTheBackground() async throws {
        func background(_ log: AgentChatLog) -> [AgentChatEvent] {
            log.events.filter { if case .background = $0 { true } else { false } }
        }
        let server = AgentChatMCPServer(command: "/usr/bin/true", environment: [:])
        let scratch = try makeScratch()
        let client = ACPClient(launch: try fakeLaunch(["--claude-background"], scratch: scratch))
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(mcpServer: server))
        _ = try await client.prompt([.text("background tests")])
        let idleAgain = AgentChatEvent.background(tasks: 0, inTurn: false)
        _ = await waitUntil(timeout: 8) { background(log).count >= 6 }
        XCTAssertEqual(background(log), [
            .background(tasks: 0, inTurn: true), .background(tasks: 1, inTurn: true), .background(tasks: 1, inTurn: false),
            .background(tasks: 0, inTurn: false), .background(tasks: 0, inTurn: true), idleAgain,
        ], "the watcher isn't work; the follow-up turn shows")
        let started = log.events.firstIndex(of: .background(tasks: 1, inTurn: true))
        let ended = log.events.firstIndex { if case .turnEnded = $0 { true } else { false } }
        XCTAssertLessThan(try XCTUnwrap(started), try XCTUnwrap(ended), "known before the turn ends")
        await client.close()

        let other = ACPClient(launch: try fakeLaunch([], scratch: scratch))
        let otherLog = AgentChatLog(other)
        _ = try await other.start()
        _ = try await other.newSession(AgentChatSessionOptions(mcpServer: server))
        _ = try await other.prompt([.text("background tests")])
        XCTAssertEqual(background(otherLog), [])
        await other.close()
    }

    /// (Project instructions, 2026-12-22) What the person wrote for the project goes word for word the way the agent takes it,
    /// when it starts and when it wakes; the servers that are off in the project go to Claude Code only, for this session.
    func testACPAgentsAreGivenAProjectsInstructionsTheirOwnWay() async throws {
        let scratch = try makeScratch()
        let words = "Answer in  English.\n\nNo emoji.\n"
        var session = ""
        func extras(_ flags: [String], resume: Bool = false) async throws -> [String: Any] {
            let client = ACPClient(launch: try fakeLaunch(["--sessions", scratch.path("sessions.json")] + flags, scratch: scratch))
            let log = AgentChatLog(client)
            let info = try await client.start()
            XCTAssertEqual(info.acceptsInstructions, flags.contains("--takes-instructions"))
            var options = AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: scratch.folder)
            options.projectInstructions = words
            options.leftOut = .init(servers: ["GitHub"], plugins: ["docs@market"], skills: ["tidy"])
            options.pluginFolders = [URL(fileURLWithPath: "/tmp/acme plugin")]
            if resume { _ = try await client.loadSession(session, cwd: scratch.folder.path, options: options) } else { session = try await client.newSession(options) }
            try await ask(client, "extras")
            let seen = await waitUntil { log.text.contains("extras: ") }
            XCTAssertTrue(seen, log.text)
            let json = try XCTUnwrap(log.text.components(separatedBy: "extras: ").last)
            await client.close()
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        }

        for resume in [false, true] {
            let claude = try await extras(["--claude-background", "--takes-instructions", "acp"], resume: resume)
            let prompt = try XCTUnwrap(claude["systemPrompt"] as? [String: Any])
            XCTAssertEqual(prompt["mode"] as? String, "append", "beside the agent's own, never instead")
            XCTAssertEqual((prompt["content"] as? [[String: Any]])?.map { $0["text"] as? String }, [words])
            let meta = (claude["meta"] as? [String: Any])?["claudeCode"] as? [String: Any]
            let own = meta?["options"] as? [String: Any], settings = own?["settings"] as? [String: Any]
            XCTAssertEqual(settings?["deniedMcpServers"] as? [[String: String]], [["serverName": "GitHub"]])
            XCTAssertEqual(settings?["enabledPlugins"] as? [String: Bool], ["docs@market": false])
            XCTAssertEqual(settings?["skillOverrides"] as? [String: String], ["tidy": "off"])
            XCTAssertEqual(own?["plugins"] as? [NSDictionary], [["type": "local", "path": "/tmp/acme plugin", "skipMcpDiscovery": true]])
            XCTAssertEqual((meta?["emitRawSDKMessages"] as? [Any])?.count, 2, "and what it told Aere before")
        }

        let antigravity = try await extras(["--takes-instructions", "antigravity"])
        XCTAssertEqual(antigravity["systemPrompt"] as? NSNull, NSNull())
        XCTAssertEqual(antigravity["meta"] as? NSDictionary, ["antigravity": ["systemPrompt": ["append": words]]])

        let neither = try await extras([])
        XCTAssertEqual(neither["systemPrompt"] as? NSNull, NSNull(), "an agent that doesn't say it takes them isn't sent any")
        XCTAssertEqual(neither["meta"] as? NSNull, NSNull())
    }

    func testACPNotSignedInIsMapped() async throws {
        let scratch = try makeScratch()
        // The agent wants a sign-in method and there is no key: session/new says auth_required.
        let launch = try fakeLaunch(["--auth-required"], scratch: scratch)
        let client = ACPClient(launch: launch)
        _ = try await client.start()
        do {
            _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:])))
            XCTFail("a signed-out agent can't open a session")
        } catch let error as AgentChatError {
            guard case .notSignedIn = error else { return XCTFail("\(error)") }
        }
        await client.close()

        // The agent exits at once with a sign-in message on stderr.
        let quitting = ACPClient(launch: try fakeLaunch(["--stderr-line", "Error: not logged in. Please log in first.", "--silent-exit", "1"], scratch: scratch))
        do {
            _ = try await quitting.start()
            XCTFail("an agent that exits can't initialize")
        } catch let error as AgentChatError {
            guard case .notSignedIn(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.lowercased().contains("log in"), message)
        }
        await quitting.close()
    }

    func testACPEmbeddedContextAndTextFallback() async throws {
        let scratch = try makeScratch()
        let chip = AgentChatContent.resource(uri: "aere://tab/1", title: "Example page", mimeType: "text/plain", text: "page body here")
        do {
            let (client, log, info) = try await startFake(scratch: scratch)
            XCTAssertTrue(info.acceptsEmbeddedContext)
            _ = try await client.prompt([.text("echo this"), chip])
            let ok12 = await waitUntil { log.chunks.count == 2 }
            XCTAssertTrue(ok12, "\(log.chunks)")
            XCTAssertEqual(log.chunks[0], "[text] echo this")
            XCTAssertEqual(log.chunks[1], "[resource uri=aere://tab/1 mime=text/plain] page body here", "a context chip is an embedded resource block")
            await client.close()
        }
        do {
            let (client, log, info) = try await startFake(["--no-embedded"], scratch: scratch)
            XCTAssertFalse(info.acceptsEmbeddedContext)
            _ = try await client.prompt([.text("echo this"), chip])
            let ok13 = await waitUntil { log.chunks.count == 2 }
            XCTAssertTrue(ok13, "\(log.chunks)")
            XCTAssertEqual(log.chunks[1], "[text] [Example page] (aere://tab/1)\npage body here", "without embeddedContext the chip is text with a header")
            await client.close()
        }
    }

    // MARK: Process lifetime

    func testACPProcessIsGoneAfterCloseAndAfterDeinit() async throws {
        let scratch = try makeScratch()
        // close(): SIGTERM to the group; the agent's own children go too.
        do {
            let launch = try fakeLaunch(["--pidfile", scratch.path("a.pid")], scratch: scratch)
            let client = ACPClient(launch: launch)
            let log = AgentChatLog(client)
            _ = try await client.start()
            let pid = try XCTUnwrap(scratch.pid("a.pid"))
            XCTAssertEqual(kill(pid, 0), 0, "the agent runs")
            XCTAssertEqual(getpgid(pid), pid, "in its own process group")
            await client.close()
            XCTAssertNotEqual(kill(pid, 0), 0, "the pid is gone as soon as close() returns")
            let ok14 = await waitUntil { log.finished }
            XCTAssertTrue(ok14)
            XCTAssertEqual(log.exits.count, 1)
            await client.close()  // idempotent
            XCTAssertEqual(log.exits.count, 1)
        }
        // deinit: a client nobody closes still takes its process with it.
        var pid: pid_t = 0
        do {
            let launch = try fakeLaunch(["--pidfile", scratch.path("b.pid")], scratch: scratch)
            var client: ACPClient? = ACPClient(launch: launch)
            _ = try await client?.start()
            pid = try XCTUnwrap(scratch.pid("b.pid"))
            XCTAssertEqual(kill(pid, 0), 0)
            client = nil
        }
        let ok15 = await processIsGone(pid)
        XCTAssertTrue(ok15, "the agent was killed when its client was released")
    }

    func testACPCloseKillsAnAgentThatIgnoresSIGTERM() async throws {
        let scratch = try makeScratch()
        let script = scratch.path("stubborn.sh")
        try "#!/bin/sh\ntrap '' TERM\necho $$ > \"\(scratch.path("s.pid"))\"\nwhile true; do sleep 1; done\n".write(toFile: script, atomically: true, encoding: .utf8)
        chmod(script, 0o755)
        let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: script), arguments: [],
                                     environment: ["PATH": "/usr/bin:/bin"], workingDirectory: scratch.folder)
        let client = ACPClient(launch: launch)
        let starting = Task { try await client.start() }
        let maybePid = await scratch.awaitPid("s.pid")
        let pid = try XCTUnwrap(maybePid)
        let started = Date()
        await client.close()
        let took = Date().timeIntervalSince(started)
        XCTAssertGreaterThan(took, 1.5, "SIGTERM is given 2 s first")
        XCTAssertLessThan(took, 6)
        XCTAssertNotEqual(kill(pid, 0), 0, "SIGKILL ended it")
        _ = try? await starting.value
    }

    /// Every zero-second request to an agent that never answers times out. (2026-12-12) The timer used to start before
    /// the request waited in `pending`: one that fired first found nothing to fail, and the request then waited with no
    /// limit. A tear model test (requests from two threads at once) hit that about once per 100–400 runs and never once
    /// the timer started after registering; this volume check guards the timeout path, it can't force that ordering.
    func testRPCZeroTimeoutsAlwaysFireAgainstASilentAgent() async throws {
        let scratch = try makeScratch()
        let channel = AgentRPCChannel(sendsVersionMember: true)
        // An agent that reads every request and never answers.
        try channel.start(AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/bin/sh"),
                                          arguments: ["-c", "exec cat >/dev/null"], environment: ["PATH": "/usr/bin:/bin"],
                                          workingDirectory: scratch.folder))
        let total = 1000
        let finished = await withTaskGroup(of: Bool.self) { group -> Int in
            for _ in 0..<total {
                group.addTask {
                    do {
                        _ = try await channel.request("ping", [:], timeout: 0)
                        return false
                    } catch AgentChatError.timedOut {
                        return true
                    } catch {
                        return false
                    }
                }
            }
            group.addTask {
                // The watchdog: anything still waiting after 20 s lost its timeout; failing it ends the wait.
                // (Test speed) Not a wait: cancelled as soon as every request timed out, so a passing run never sleeps here.
                try? await Task.sleep(for: .seconds(20))
                channel.failAll(AgentChatError.closed)
                return false
            }
            var timedOut = 0
            for await result in group {
                if result { timedOut += 1 }
                if timedOut == total { group.cancelAll() }
            }
            return timedOut
        }
        XCTAssertEqual(finished, total, "every zero-second request timed out instead of waiting for an answer")
        await channel.close()
    }

    func testACPLaunchFailureIsAnErrorNotACrash() async throws {
        let scratch = try makeScratch()
        let launch = AgentChatLaunch(protocolKind: .acp, executable: URL(fileURLWithPath: "/nonexistent/agent"), arguments: [],
                                     environment: [:], workingDirectory: scratch.folder)
        let client = ACPClient(launch: launch)
        do {
            _ = try await client.start()
            XCTFail("a missing program can't start")
        } catch let error as AgentChatError {
            guard case .launchFailed = error else { return XCTFail("\(error)") }
        }
    }
}
