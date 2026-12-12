@testable import Aere_Browser
import AereAgentKit
import Darwin
import Foundation
import XCTest

/// (M18 Phase 5, acp-client QA) A hostile agent as a REAL child process (`AgentPaneHostileAgent.py`): floods, strays,
/// unsupported requests, hostile file paths, permission storms, a closed stdout, endless and binary lines, children that
/// outlive their agent, and every cancel / close ordering. Lessons #1714–#1722 (docs/features/m18-agent-pane.md).
extension AgentPaneE2ETests {
    var hostileScript: URL {
        get throws {
            try XCTUnwrap(Bundle(for: AgentPaneE2ETests.self).url(forResource: "AgentPaneHostileAgent", withExtension: "py"),
                          "the hostile agent script is bundled into the E2E target")
        }
    }

    func hostileLaunch(codex: Bool = false, _ extra: [String] = [], scratch: AgentPaneScratch,
                       environment: [String: String] = [:]) throws -> AgentChatLaunch {
        var env = ["PATH": "/usr/bin:/bin", "HOME": scratch.folder.path, "LANG": "en_US.UTF-8"]
        env.merge(environment) { $1 }
        return AgentChatLaunch(protocolKind: codex ? .codexAppServer : .acp, executable: URL(fileURLWithPath: "/usr/bin/python3"),
                               arguments: [try hostileScript.path, codex ? "--codex" : "--acp"] + extra, environment: env,
                               workingDirectory: scratch.folder)
    }

    func startHostile(codex: Bool = false, _ extra: [String] = [], scratch: AgentPaneScratch, folder: URL? = nil,
                      environment: [String: String] = [:]) async throws -> (client: any AgentChatClient, log: AgentChatLog) {
        let launch = try hostileLaunch(codex: codex, extra, scratch: scratch, environment: environment)
        let client: any AgentChatClient = codex ? CodexAppServerClient(launch: launch, projectFolder: folder)
                                                : ACPClient(launch: launch, projectFolder: folder)
        let log = AgentChatLog(client)
        _ = try await client.start()
        _ = try await client.newSession(AgentChatSessionOptions(
            mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: ["AERE_CLIENT_TOKEN": "placeholder-key"]),
            projectFolder: folder))
        return (client, log)
    }

    /// The agent's `rpc:` answers: one JSON array, one entry per request.
    func rpc(_ client: any AgentChatClient, _ log: AgentChatLog, _ calls: [[String: Any]]) async throws -> [[String: Any]] {
        let data = try JSONSerialization.data(withJSONObject: calls)
        let before = log.chunks.count
        try await ask(client, "rpc:" + String(decoding: data, as: UTF8.self))
        let arrived = await waitUntil(timeout: 20) { log.chunks.count > before }
        XCTAssertTrue(arrived, "the agent reported its answers")
        let report = try XCTUnwrap(log.chunks.last)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(report.utf8)) as? [[String: Any]], report)
    }

    // MARK: Floods and strays

    func testQAFloodOfUpdatesKeepsOrderAndStrayTrafficIsIgnored() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(scratch: scratch)
        let count = 5000
        let reason = try await ask(client, "flood:\(count)")
        XCTAssertEqual(reason, .endTurn)
        let all = await waitUntil(timeout: 30) { log.chunks.count == count + 1 }
        XCTAssertTrue(all, "\(log.chunks.count) chunks")
        XCTAssertEqual(Array(log.chunks.prefix(count)), (0..<count).map(String.init), "in order, none lost")
        XCTAssertEqual(log.chunks.last, "flood done")
        XCTAssertTrue(log.failures.isEmpty, "stray responses, unknown notifications and odd updates are quiet: \(log.failures)")
        XCTAssertEqual(log.permissions.count, 0)
        // Still usable afterwards.
        try await ask(client, "after")
        let ok = await waitUntil { log.text.hasSuffix("ok: after") }
        XCTAssertTrue(ok)
        await client.close()
    }

    func testQAUnsupportedAndOddRequestsAreAnsweredNeverCrash() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(scratch: scratch)
        let answers = try await rpc(client, log, [
            ["method": "terminal/create", "params": ["command": "rm", "args": ["-rf", "/"]]],
            ["method": "fs/read_text_file", "params": ["path": "/etc/passwd"]],       // no project folder
            ["method": "fs/write_text_file", "params": ["path": "/tmp/x", "content": "x"]],
            ["method": "", "params": [:]],
            ["method": "session/request_permission", "params": ["options": []]],      // nothing to choose from
            ["method": "session/request_permission", "params": ["options": "nope", "toolCall": 5]],
            ["method": "session/request_permission", "params": ["options": [["name": "no id"], 7, NSNull()]]],
        ])
        XCTAssertEqual(answers.count, 7)
        for index in 0..<4 {
            let error = try XCTUnwrap(answers[index]["error"] as? [String: Any], "\(answers[index])")
            XCTAssertEqual(error["code"] as? Int, -32601)
        }
        for index in 4..<7 {
            let result = try XCTUnwrap(answers[index]["result"] as? [String: Any], "\(answers[index])")
            XCTAssertEqual((result["outcome"] as? [String: Any])?["outcome"] as? String, "cancelled", "\(answers[index])")
        }
        XCTAssertEqual(log.permissions.count, 0, "a request without usable options never reaches the person")
        await client.close()
    }

    func testQAForeignSessionUpdatesAndAnswersTwiceAreIgnored() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(scratch: scratch)
        try await ask(client, "dupid")
        try await ask(client, "next")
        let ok = await waitUntil { log.text.hasSuffix("ok: next") }
        XCTAssertTrue(ok, log.text)
        XCTAssertFalse(log.text.contains("FOREIGN"), "an update for another session is dropped: \(log.text)")
        await client.close()
    }

    // MARK: File paths

    func testQAFilePathMatrixAndHugeNumbers() async throws {
        let scratch = try makeScratch()
        let fm = FileManager.default
        let project = scratch.folder.appendingPathComponent("project", isDirectory: true)
        let outside = scratch.folder.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: project.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try "one\ntwo\nthree".write(to: project.appendingPathComponent("in.txt"), atomically: true, encoding: .utf8)
        try "deep".write(to: project.appendingPathComponent("sub/deep.txt"), atomically: true, encoding: .utf8)
        try "secret".write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: project.appendingPathComponent("link-out.txt"), withDestinationURL: outside.appendingPathComponent("secret.txt"))
        try fm.createSymbolicLink(at: project.appendingPathComponent("link-dir"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: project.appendingPathComponent("link-in.txt"), withDestinationURL: project.appendingPathComponent("in.txt"))
        try fm.createSymbolicLink(at: project.appendingPathComponent("dangling"), withDestinationURL: outside.appendingPathComponent("new.txt"))
        XCTAssertEqual(mkfifo(project.appendingPathComponent("pipe").path, 0o600), 0)
        let root = project.resolvingSymlinksInPath().path

        func read(_ path: String, line: Any? = nil, limit: Any? = nil) -> [String: Any] {
            var params: [String: Any] = ["path": path]
            if let line { params["line"] = line }
            if let limit { params["limit"] = limit }
            return ["method": "fs/read_text_file", "params": params]
        }
        func write(_ path: String, _ content: String = "written") -> [String: Any] {
            ["method": "fs/write_text_file", "params": ["path": path, "content": content]]
        }
        let calls: [[String: Any]] = [
            read("in.txt"),                                            // 0 relative
            read("\(root)/in.txt"),                                    // 1 ok
            read("\(root)/../outside/secret.txt"),                     // 2 dot-dot
            read("\(root)/sub/../in.txt"),                             // 3 dot-dot that stays inside
            read("\(root)/link-out.txt"),                              // 4 symlink out
            read("\(root)/link-dir/secret.txt"),                       // 5 symlinked folder out
            read("\(root)/link-in.txt"),                               // 6 symlink in
            read("/etc/passwd"),                                       // 7
            read("\(root)/in.txt\u{0}.png"),                           // 8 NUL
            read(root + "/" + String(repeating: "a", count: 1_000_000)),// 9 huge name
            read("\(root)/in.txt", line: NSNumber(value: Int.min)),    // 10 would trap on `line - 1`
            read("\(root)/in.txt", line: 2, limit: NSNumber(value: Int.max)), // 11 would trap on `start + limit`
            read("\(root)/in.txt", line: NSNumber(value: Int.max)),    // 12
            read("\(root)/in.txt", line: 1e30, limit: -5),             // 13 a float, a negative limit
            read("\(root)/in.txt", line: 2, limit: 0),                 // 14
            read(root),                                                // 15 the folder itself
            read("\(root)/pipe"),                                      // 16 a fifo must not block
            read("\(root)/sub"),                                       // 17 a directory
            write("\(root)/new.txt"),                                  // 18 ok
            write("\(root)/../outside/evil.txt"),                      // 19
            write("\(root)/link-out.txt"),                             // 20 symlink to a file outside
            write("\(root)/dangling"),                                 // 21 dangling link to a new file outside
            write("\(root)/nodir/x.txt"),                              // 22 missing folder
            write(root),                                               // 23 the folder
            write("\(root)/big.txt", String(repeating: "x", count: 3 * 1024 * 1024)), // 24
            write("\(root)/link-dir/evil.txt"),                        // 25 through a symlinked folder
            read(root + "/../project/in.txt"),                         // 26 leaves and re-enters: ok
        ]
        let (client, log) = try await startHostile(scratch: scratch, folder: project)
        let a = try await rpc(client, log, calls)
        XCTAssertEqual(a.count, calls.count, "every request got an answer (no trap, no hang)")
        func content(_ i: Int) -> String? { (a[i]["result"] as? [String: Any])?["content"] as? String }
        func failed(_ i: Int) -> Bool { a[i]["error"] != nil }
        XCTAssertTrue(failed(0))
        XCTAssertEqual(content(1), "one\ntwo\nthree")
        for i in [2, 4, 5, 7, 8, 9, 15, 16, 17] { XCTAssertTrue(failed(i), "case \(i) must be refused: \(a[i])") }
        XCTAssertEqual(content(3), "one\ntwo\nthree")
        XCTAssertEqual(content(6), "one\ntwo\nthree")
        XCTAssertEqual(content(10), "one\ntwo\nthree", "Int.min line = from the start")
        XCTAssertEqual(content(11), "two\nthree", "Int.max limit = to the end")
        XCTAssertEqual(content(12), "", "a line past the end is empty")
        XCTAssertNotNil(content(13), "\(a[13])")
        XCTAssertEqual(content(14), "")
        XCTAssertFalse(failed(18), "\(a[18])")
        XCTAssertEqual(try String(contentsOf: project.appendingPathComponent("new.txt"), encoding: .utf8), "written")
        for i in [19, 20, 23, 24, 25, 22] { XCTAssertTrue(failed(i), "case \(i) must be refused: \(a[i])") }
        XCTAssertNotNil(content(26) ?? (failed(26) ? "refused" : nil))
        XCTAssertFalse(fm.fileExists(atPath: outside.appendingPathComponent("evil.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: outside.appendingPathComponent("new.txt").path), "the dangling link was not written through")
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("secret.txt"), encoding: .utf8), "secret")
        XCTAssertFalse(fm.fileExists(atPath: project.appendingPathComponent("big.txt").path))
        await client.close()
    }

    func testQASandboxLineAndLimitNeverTrap() throws {
        let scratch = try makeScratch()
        try "a\nb\nc".write(toFile: scratch.path("t.txt"), atomically: true, encoding: .utf8)
        let sandbox = AgentChatFileSandbox(folder: scratch.folder)
        let path = scratch.folder.resolvingSymlinksInPath().appendingPathComponent("t.txt").path
        XCTAssertEqual(try sandbox.read(path: path, line: Int.min, limit: nil), "a\nb\nc")
        XCTAssertEqual(try sandbox.read(path: path, line: Int.max, limit: Int.max), "")
        XCTAssertEqual(try sandbox.read(path: path, line: 2, limit: Int.max), "b\nc")
        XCTAssertEqual(try sandbox.read(path: path, line: nil, limit: Int.min), "")
        XCTAssertEqual(try sandbox.read(path: path, line: Int.max - 1, limit: Int.max), "")
        XCTAssertEqual(try sandbox.read(path: path, line: 0, limit: 2), "a\nb")
    }

    // MARK: Permission storms

    func testQAPermissionStormIsCappedAndEveryRequestIsAnswered() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(scratch: scratch)
        let turn = Task { try await client.prompt([.text("storm:60")]) }
        let capped = await waitUntil(timeout: 10) { log.permissions.count >= ACPClient.maxPendingPermissions }
        XCTAssertTrue(capped)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(log.permissions.count, ACPClient.maxPendingPermissions, "no more cards than the cap")
        // The first answer frees a place; a later request could take it.
        let first = try XCTUnwrap(log.permissions.first)
        await client.respond(to: first.id, with: .selected(optionID: "allow"))
        await client.cancel()
        let reason = try await turn.value
        XCTAssertEqual(reason, .endTurn)
        let report = await waitUntil(timeout: 15) { log.text.contains("storm:") }
        XCTAssertTrue(report, log.text)
        XCTAssertTrue(log.text.contains("cancelled=59 other=1"), "59 answered cancelled (44 at once, 15 by cancel), 1 allowed: \(log.text)")
        await client.close()
    }

    func testQACodexPermissionStormIsCapped() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(codex: true, scratch: scratch)
        let turn = Task { try await client.prompt([.text("storm:50")]) }
        let capped = await waitUntil(timeout: 10) { log.permissions.count >= CodexAppServerClient.maxPendingPermissions }
        XCTAssertTrue(capped)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(log.permissions.count, CodexAppServerClient.maxPendingPermissions)
        await client.cancel()
        _ = try await turn.value
        let report = await waitUntil(timeout: 15) { log.text.contains("storm:") }
        XCTAssertTrue(report, log.text)
        XCTAssertTrue(log.text.contains("refused=50 other=0"), log.text)
        await client.close()
    }

    // MARK: Closed stdout, endless lines, binary garbage

    func testQAAgentThatClosesStdoutButStaysAliveEndsTheChat() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(["--pidfile", scratch.path("h.pid")], scratch: scratch)
        let pid = try XCTUnwrap(scratch.pid("h.pid"))
        let turn = Task { try await client.prompt([.text("closestdout")]) }
        // While it is silent (grace period) the app must not spin.
        try await Task.sleep(for: .milliseconds(200))
        var before = rusage(); getrusage(RUSAGE_SELF, &before)
        try await Task.sleep(for: .milliseconds(600))
        var after = rusage(); getrusage(RUSAGE_SELF, &after)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        let cpu = (seconds(after.ru_utime) + seconds(after.ru_stime)) - (seconds(before.ru_utime) + seconds(before.ru_stime))
        print("ACP-QA-METRIC cpu seconds over 0.6 s with a silent agent: \(cpu)")
        XCTAssertLessThan(cpu, 0.4, "a closed pipe must not turn the read source into a busy loop")
        do {
            _ = try await turn.value
            XCTFail("the turn can't end normally")
        } catch let error as AgentChatError {
            XCTAssertEqual(error, .closed)
        }
        let finished = await waitUntil(timeout: 6) { log.finished }
        XCTAssertTrue(finished, "the events end: \(log.events)")
        XCTAssertEqual(log.exits.count, 1)
        let gone = await processIsGone(pid)
        XCTAssertTrue(gone, "the silent agent was ended")
        await client.close()
    }

    func testQAEndlessLineThenNewlineThenNormalTrafficRecovers() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(scratch: scratch)
        try await ask(client, "endless")
        let ok = await waitUntil(timeout: 20) { log.text.contains("after endless") }
        XCTAssertTrue(ok, "\(log.failures)")
        XCTAssertEqual(log.failures.filter { $0.contains("8 MiB") }.count, 1, "one report for one endless line: \(log.failures)")
        try await ask(client, "again")
        let again = await waitUntil { log.text.hasSuffix("ok: again") }
        XCTAssertTrue(again)
        await client.close()
    }

    func testQABinaryGarbageAndDeepJSONAreFailuresNotCrashes() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(scratch: scratch)
        try await ask(client, "binary")
        let ok = await waitUntil(timeout: 20) { log.text.contains("after binary") }
        XCTAssertTrue(ok, "\(log.failures)")
        XCTAssertGreaterThanOrEqual(log.failures.count, 5, "each broken line is one failure event: \(log.failures)")
        for failure in log.failures { XCTAssertLessThanOrEqual(failure.count, 300) }
        try await ask(client, "again")
        let again = await waitUntil { log.text.hasSuffix("ok: again") }
        XCTAssertTrue(again, "the stream is still in step")
        await client.close()
    }

    // MARK: Process groups

    func testQAGrandchildDiesWithTheGroupOnCloseAndWhenTheAgentExits() async throws {
        let scratch = try makeScratch()
        // close(): the agent's child goes with it.
        do {
            let (client, _) = try await startHostile(["--pidfile", scratch.path("a.pid"), "--childpidfile", scratch.path("c1.pid")], scratch: scratch)
            try await ask(client, "child")
            let maybeChild = await scratch.awaitPid("c1.pid")
            let child = try XCTUnwrap(maybeChild)
            XCTAssertEqual(kill(child, 0), 0)
            await client.close()
            let gone = await processIsGone(child)
            XCTAssertTrue(gone, "the grandchild died with the group")
        }
        // The agent exits and leaves its child behind: the group is killed at exit.
        do {
            let (client, log) = try await startHostile(["--childpidfile", scratch.path("c2.pid")], scratch: scratch)
            let turn = Task { try? await client.prompt([.text("orphan")]) }
            let maybeOrphan = await scratch.awaitPid("c2.pid")
            let child = try XCTUnwrap(maybeOrphan)
            let ended = await waitUntil(timeout: 10) { log.finished }
            XCTAssertTrue(ended)
            let gone = await processIsGone(child)
            XCTAssertTrue(gone, "an orphaned child of an exited agent is killed")
            _ = await turn.value
            await client.close()
        }
    }

    // MARK: Cancel / close races

    func testQACloseDuringInitializeAndUseAfterClose() async throws {
        let scratch = try makeScratch()
        let launch = try hostileLaunch(["--pidfile", scratch.path("i.pid"), "--initialize", "never"], scratch: scratch)
        let client = ACPClient(launch: launch)
        let log = AgentChatLog(client)
        let starting = Task { try await client.start() }
        let initPid = await scratch.awaitPid("i.pid")
        XCTAssertNotNil(initPid)
        let began = Date()
        async let first: Void = client.close()
        async let second: Void = client.close()   // two closes at once
        _ = await (first, second)
        XCTAssertLessThan(Date().timeIntervalSince(began), 6)
        do {
            _ = try await starting.value
            XCTFail("start can't succeed after close")
        } catch let error as AgentChatError {
            XCTAssertEqual(error, .closed)
        }
        let finished = await waitUntil { log.finished }
        XCTAssertTrue(finished)
        XCTAssertEqual(log.exits.count, 1, "exited exactly once")
        // Everything after close is an error, never a hang.
        do { _ = try await client.prompt([.text("x")]); XCTFail() } catch {}
        do { _ = try await client.newSession(AgentChatSessionOptions(mcpServer: AgentChatMCPServer(command: "/usr/bin/true", environment: [:]), projectFolder: nil)); XCTFail() } catch {}
        await client.respond(to: "perm-1", with: .cancelled)
        await client.cancel()
        await client.close()
        XCTAssertEqual(log.exits.count, 1)
    }

    func testQAStartAfterCloseStartsNoProcess() async throws {
        let scratch = try makeScratch()
        for codex in [false, true] {
            let launch = try hostileLaunch(codex: codex, ["--pidfile", scratch.path("never-\(codex).pid")], scratch: scratch)
            let client: any AgentChatClient = codex ? CodexAppServerClient(launch: launch) : ACPClient(launch: launch)
            await client.close()
            do { _ = try await client.start(); XCTFail("a closed client can't start") } catch let error as AgentChatError {
                XCTAssertEqual(error, .closed)
            }
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.path("never-\(codex).pid")), "no program was started")
        }
    }

    func testQAFailedStartLeavesNoProgramBehind() async throws {
        let scratch = try makeScratch()
        // initialize answered with something that isn't an object
        do {
            let launch = try hostileLaunch(["--pidfile", scratch.path("g.pid"), "--initialize", "garbage"], scratch: scratch)
            let client = ACPClient(launch: launch)
            let log = AgentChatLog(client)
            do { _ = try await client.start(); XCTFail() } catch let error as AgentChatError {
                guard case .protocolError = error else { return XCTFail("\(error)") }
            }
            let pid = try XCTUnwrap(scratch.pid("g.pid", timeout: 0))
            let gone = await processIsGone(pid)
            XCTAssertTrue(gone, "a failed start closes the program without anyone calling close()")
            let finished = await waitUntil { log.finished }
            XCTAssertTrue(finished)
        }
        // codex that isn't signed in
        do {
            let launch = try fakeLaunch(codex: true, ["--pidfile", scratch.path("n.pid"), "--auth-required"], scratch: scratch)
            let client = CodexAppServerClient(launch: launch)
            do { _ = try await client.start(); XCTFail() } catch let error as AgentChatError {
                guard case .notSignedIn = error else { return XCTFail("\(error)") }
            }
            let pid = try XCTUnwrap(scratch.pid("n.pid", timeout: 0))
            let gone = await processIsGone(pid)
            XCTAssertTrue(gone, "not signed in ends the codex process too")
        }
    }

    func testQARapidCancelsOverlappingPromptsAndBlindAnswersAreSafe() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        let turn = Task { try await client.prompt([.text("cancel")]) }
        let waiting = await waitUntil { log.text == "waiting" }
        XCTAssertTrue(waiting)
        // A second prompt while one runs is refused, not queued behind it.
        do { _ = try await client.prompt([.text("again")]); XCTFail() } catch let error as AgentChatError {
            guard case .protocolError = error else { return XCTFail("\(error)") }
        }
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<100 {
                group.addTask {
                    await client.cancel()
                    await client.respond(to: "perm-\(index)", with: .selected(optionID: "x"))
                }
            }
        }
        let reason = try await turn.value
        XCTAssertEqual(reason, .cancelled)
        // The log hears the turn's end through the event stream, a moment after the prompt returns.
        _ = await waitUntil(timeout: 3) { !log.turnEnds.isEmpty }
        XCTAssertEqual(log.turnEnds, [.cancelled])
        // The chat still works after a storm of cancels.
        try await ask(client, "stream")
        let ok = await waitUntil { log.chunks.suffix(3) == ["Hello", ", ", "world"] }
        XCTAssertTrue(ok, "\(log.chunks)")
        await client.close()
    }

    func testQAPromptInFlightWhenTheClientClosesThrowsClosed() async throws {
        let scratch = try makeScratch()
        let (client, log, _) = try await startFake(scratch: scratch)
        let turn = Task { try await client.prompt([.text("cancel")]) }
        let waiting = await waitUntil { log.text == "waiting" }
        XCTAssertTrue(waiting)
        await client.close()
        do { _ = try await turn.value; XCTFail("the turn can't end normally") } catch let error as AgentChatError {
            XCTAssertEqual(error, .closed)
        }
        XCTAssertEqual(log.exits.count, 1)
    }

    func testQACodexCancelBeforeTheTurnHasAnIdStillInterrupts() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(codex: true, scratch: scratch)
        let turn = Task { try await client.prompt([.text("slowstart")]) }
        try await Task.sleep(for: .milliseconds(250))     // turn/start is not answered yet (the agent waits 0.8 s)
        await client.cancel()
        let reason = try await turn.value
        XCTAssertEqual(reason, .cancelled, "the turn was interrupted once it had an id")
        XCTAssertTrue(log.text.contains("interrupted=yes"), log.text)
        await client.close()
    }

    func testQACodexOddItemsAreQuietAndNeverCrash() async throws {
        let scratch = try makeScratch()
        let (client, log) = try await startHostile(codex: true, scratch: scratch)
        try await ask(client, "emptyitems")
        let ok = await waitUntil { log.text.contains("survived") }
        XCTAssertTrue(ok, "\(log.events)")
        await client.close()
    }
}
