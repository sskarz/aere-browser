@testable import Aere_Browser
import AereAgentKit
import AppKit
import Foundation
import XCTest

/// (Review round 2026-12-11, #1660–#1667) Who is asking: "Always" and command-line sessions belong to a Connect key
/// (`AERE_CLIENT_TOKEN`), never to a name the client chose; the card says when a name is unchecked and which program
/// started the helper; stdin EOF drains answers; `--socket` only before the command; boolean cancel ids; the queue cap.
/// Everything through the built helper.
extension AgentBridgeE2ETests {
    private func consentText(_ identifier: String) -> String? {
        guard let window = AereAppController.shared.browserControllers.first?.window else { return nil }
        return driver.findViews(identifier: identifier, in: window).first.flatMap { ($0 as? NSTextField)?.stringValue }
    }

    /// #1660: a client that names itself after a remembered agent, without its key, still meets the card (marked
    /// unverified, no Always); a wrong key is the same; the right key connects without a card.
    func testConsentNameSpoofWithoutKeyGetsCard() async throws {
        try await startAgents()
        let real = useAgentKey(name: "Claude Code", always: true)

        // No key, same name.
        let spoof = try mcpClient(env: environmentWithoutKey())
        spoof.send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                  "clientInfo": ["name": "Claude Code", "version": "1"]])
        let card = try await waitForConsentCard()
        XCTAssertFalse(card.isVerified)
        XCTAssertEqual(consentText("aere.agentConsentTitle"), "\u{201C}Claude Code\u{201D} (unverified name) wants to use Aere")
        let origin = try XCTUnwrap(consentText("aere.agentConsentOrigin"))
        XCTAssertTrue(origin.contains("can't check it"), origin)
        // #1661: the program that started the helper, as Aere checked it (here: the test host).
        let caller = try XCTUnwrap(AgentBridgeServer.shared.callers.last ?? nil)
        XCTAssertTrue(origin.contains("Started by \(caller.name)"), origin)
        XCTAssertEqual(caller.parentPID, getpid(), "the helper's parent is this test host")
        XCTAssertNotEqual(caller.signature, AgentBridgeCaller.unverifiedSignature, "the test host is signed")
        XCTAssertNil(AgentBridgeServer.shared.helloClientIDs.last ?? nil, "no key was sent")
        try await pressConsent("aere.agentConsent.deny")
        XCTAssertEqual(consent.allowedClients, [real.clientID: "Claude Code"], "the real agent's answer is untouched")

        // A well-formed key Aere never issued: unverified too.
        let forged = try mcpClient(env: environment([AgentClientTokens.environmentName: AgentClientTokens.newToken()]))
        forged.send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                   "clientInfo": ["name": "Claude Code", "version": "1"]])
        let forgedCard = try await waitForConsentCard()
        XCTAssertFalse(forgedCard.isVerified)
        try await pressConsent("aere.agentConsent.deny")
        XCTAssertEqual(consent.shownCount, 2)

        // The right key: no card, and the session carries the key's name, whatever the client says.
        let keyed = try mcpClient()
        _ = await keyed.initialize(name: "Anything")
        let tabs = await keyed.call("tabs")
        XCTAssertEqual(tabs?.isToolError, false)
        XCTAssertEqual(consent.shownCount, 2, "no card for the key remembered as Always")
        XCTAssertEqual(AgentBridgeServer.shared.helloClientIDs.last ?? nil, real.clientID)
        XCTAssertEqual(AgentMCPServer.liveServers.compactMap { $0.session?.agent.displayName }, ["Claude Code"])
    }

    /// (2026-12-24) An agent's settings only say where its key is: the helper reads it there, for its tools and its command
    /// line. A file that is gone, or holds something else, is no key: the person is asked.
    func testAKeyInAFileIsTheAgentsKey() async throws {
        try await startAgents()
        let real = useAgentKey(name: "Claude Code", always: true)
        let file = tempHome.appendingPathComponent("Aere's keys/claudeCode-mcp")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((XCTUnwrap(agentToken) + "\n").utf8).write(to: file)
        let env = environment([AgentClientTokens.environmentName: AgentKeyFile.value(for: file)])

        let client = try mcpClient(env: env)
        _ = await client.initialize(name: "Anything")
        let tabs = await client.call("tabs")
        XCTAssertEqual(tabs?.isToolError, false)
        XCTAssertEqual(AgentBridgeServer.shared.helloClientIDs.last ?? nil, real.clientID)
        let line = try await runCLI(["tabs"], env: env)
        XCTAssertEqual(line.code, 0, line.stderr)
        XCTAssertEqual(consent.shownCount, 0, "no card for the key remembered as Always")

        try Data("something else".utf8).write(to: file)
        for _ in 0..<2 {
            let stranger = try mcpClient(env: env)
            stranger.send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                         "clientInfo": ["name": "Claude Code", "version": "1"]])
            let card = try await waitForConsentCard()
            XCTAssertFalse(card.isVerified)
            XCTAssertNil(AgentBridgeServer.shared.helloClientIDs.last ?? nil, "nothing was sent as a key")
            try await pressConsent("aere.agentConsent.deny")
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// #1660 migration: name-keyed "Always" answers from before keys existed are dropped when the bridge starts, so
    /// a client naming itself "claude code" asks again.
    func testConsentLegacyAllowedClientsDroppedAtStart() async throws {
        AereSettings.shared.defaults.set(["claude code": "Claude Code", "cli:zsh": "zsh (aere command line)"],
                                         forKey: AgentBridgeConsent.allowedClientsKey)
        XCTAssertTrue(consent.allowedClients.isEmpty, "never honoured")
        try await startAgents()
        let raw = AereSettings.shared.defaults.dictionary(forKey: AgentBridgeConsent.allowedClientsKey) ?? [:]
        XCTAssertTrue(raw.isEmpty, "dropped from the defaults: \(raw)")
        let client = try mcpClient(env: environmentWithoutKey())
        client.send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                   "clientInfo": ["name": "Claude Code", "version": "1"]])
        _ = try await waitForConsentCard()
        try await pressConsent("aere.agentConsent.deny")
    }

    /// #1662: a command line without a key never joins another agent's command-line session; its "Allow once" covers
    /// that one invocation (the session closes after it), and the next one asks again.
    func testCommandLineWithoutKeyGetsItsOwnOneShotSession() async throws {
        try await startAgents()
        let keyed = useAgentKey(name: "Codex (aere command line)", always: true, via: "cli")
        let first = try await runCLI(["tabs"])
        XCTAssertEqual(first.code, 0, first.stderr)
        let shared = try XCTUnwrap(AgentBridgeCLI.shared.sessionIDs[keyed.clientID])
        XCTAssertEqual(openSessionIDs, [shared])
        XCTAssertEqual(consent.shownCount, 0)

        // Another program, no key: a card of its own; Deny leaves the keyed session alone.
        let stranger = try launchHelper(["tabs"], env: environmentWithoutKey())
        stranger.closeInput()
        let card = try await waitForConsentCard()
        XCTAssertFalse(card.isVerified)
        XCTAssertTrue(card.agentName.hasSuffix("(aere command line)"), card.agentName)
        try await pressConsent("aere.agentConsent.deny")
        let deniedCode = await waitForExit(stranger, timeout: 30)
        XCTAssertEqual(deniedCode, 2)
        XCTAssertEqual(openSessionIDs, [shared])

        // Allow once: this invocation runs in a session of its own, closed when it ends.
        let once = try launchHelper(["tabs"], env: environmentWithoutKey())
        once.closeInput()
        _ = try await waitForConsentCard()
        try await pressConsent("aere.agentConsent.once")
        let onceCode = await waitForExit(once, timeout: 30)
        XCTAssertEqual(onceCode, 0, once.stderrText)
        let closed = await waitUntil(timeout: 5) { self.openSessionIDs == [shared] }
        XCTAssertTrue(closed, "the one-shot session ended with its command: \(openSessionIDs)")
        XCTAssertEqual(Array(AgentBridgeCLI.shared.sessionIDs.keys), [keyed.clientID])

        // The next key-less invocation asks again.
        let again = try launchHelper(["tabs"], env: environmentWithoutKey())
        again.closeInput()
        _ = try await waitForConsentCard()
        XCTAssertEqual(consent.shownCount, 3)
        try await pressConsent("aere.agentConsent.deny")
        _ = await waitForExit(again, timeout: 30)

        // The keyed agent still uses its own session.
        let later = try await runCLI(["tabs"])
        XCTAssertEqual(later.code, 0, later.stderr)
        XCTAssertEqual(AgentBridgeCLI.shared.sessionIDs[keyed.clientID], shared)
    }

    /// #1663: `aere mcp` whose stdin ends while a call runs still delivers that call's answer, then exits.
    func testMCPHelperDrainsAnswersAfterStdinEOF() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Claude Code", always: true)
        let client = try mcpClient()
        _ = await client.initialize()
        _ = await client.call("navigate", ["url": fixtureURL("/bridge/page").absoluteString])
        fake.holds["find"] = 1.5
        client.send("tools/call", ["name": "find", "arguments": ["query": "late"]], id: 41)
        _ = await waitUntil(timeout: 10) { self.fake.calls.contains("find late") }
        client.helper.closeInput()
        let code = await waitForExit(client.helper, timeout: 30)
        XCTAssertEqual(code, 0, client.helper.stderrText)
        let answer = client.helper.takeLine { ($0["id"] as? Int) == 41 }
        XCTAssertNotNil(answer?["result"], "the answer arrived after stdin ended: \(client.helper.stdoutText.suffix(400))")
        XCTAssertTrue(fake.completed.contains("find late"), "the call ran to the end")
        let clean = await waitUntil(timeout: 10) { AgentBridgeServer.shared.connectionCount == 0 && self.openSessionIDs.isEmpty }
        XCTAssertTrue(clean, "the connection and session end once drained")
    }

    /// #1664: `--socket` is the helper's only before the command word; after it, it is the command's text.
    func testSocketOptionOnlyBeforeCommandWord() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Aere Browser Dev (aere command line)", always: true, via: "cli")
        _ = try await runCLI(["navigate", fixtureURL("/bridge/page").absoluteString])
        let nowhere = tempHome.appendingPathComponent("nowhere.sock").path
        let typed = try await runCLI(["type", "t2", "--", "--socket", nowhere], env: environment(["AERE_HELPER_NO_LAUNCH": "1"]))
        XCTAssertEqual(typed.code, 0, "reached Aere on the usual socket: \(typed.stderr)")
        XCTAssertTrue(fake.completed.contains("type t2"), "\(fake.completed)")
        // Before the command word it still picks the socket.
        let lead = try await runCLI(["--socket", nowhere, "tabs"], env: environment(["AERE_HELPER_NO_LAUNCH": "1"]))
        XCTAssertEqual(lead.code, 3, "nothing listens there: \(lead.stderr)")
        let right = try await runCLI(["--socket", socketPath, "tabs"], env: environment(["AERE_HELPER_NO_LAUNCH": "1"]))
        XCTAssertEqual(right.code, 0, right.stderr)
    }

    /// #1665: `notifications/cancelled` with `requestId: true` doesn't cancel request 1 (JSON true isn't the number 1).
    func testMCPBooleanCancelIDIsIgnored() async throws {
        try await startAgents()
        try await grantFixtureOrigin()
        useAgentKey(name: "Claude Code", always: true)
        let client = try mcpClient()
        _ = await client.initialize()
        _ = await client.call("navigate", ["url": fixtureURL("/bridge/page").absoluteString])
        fake.holds["find"] = 1.0
        client.send("tools/call", ["name": "find", "arguments": ["query": "kept"]], id: 1)
        _ = await waitUntil(timeout: 10) { self.fake.calls.contains("find kept") }
        client.notify("notifications/cancelled", ["requestId": true, "reason": "boolean"])
        let reply = await client.response(1, timeout: 20)
        let result = try XCTUnwrap(reply?["result"] as? [String: Any], "\(String(describing: reply))")
        XCTAssertFalse(result.isToolError, result.resultText)
        XCTAssertTrue(fake.completed.contains("find kept"), "not cancelled")
    }

    /// Security L6: at most `maxQueued` questions wait (the rest are denied at once) and at most
    /// `maxPerUnverifiedName` key-less clients of one name.
    func testConsentQueueIsCapped() async throws {
        try await startAgents()
        AgentBridgeConsent.maxQueued = 3
        addTeardownBlock { @MainActor in
            AgentBridgeConsent.maxQueued = 8
            AgentBridgeConsent.maxPerUnverifiedName = 2
        }
        func ask(_ name: String) throws -> BridgeMCPClient {
            let client = try mcpClient(env: environmentWithoutKey())
            client.send("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any],
                                       "clientInfo": ["name": name, "version": "1"]])
            return client
        }
        // Three of one name: the third is refused at once.
        let sameName = try (0..<3).map { _ in try ask("Flood") }
        _ = try await waitForConsentCard()
        let refusedSame = await waitUntil(timeout: 10) { self.consent.refusedQuestions == 1 }
        XCTAssertTrue(refusedSame, "the third same-name question was refused (\(consent.refusedQuestions))")
        // One more distinct name fills the queue (3); a fourth distinct name is refused.
        let other = try ask("Other")
        _ = await waitUntil(timeout: 10) { self.consent.queuedCount == 3 }
        XCTAssertEqual(consent.queuedCount, 3)
        let overflow = try ask("Overflow")
        let refusedFull = await waitUntil(timeout: 10) { self.consent.refusedQuestions == 2 }
        XCTAssertTrue(refusedFull, "a full queue refuses at once (\(consent.refusedQuestions))")
        XCTAssertEqual(consent.queuedCount, 3)
        XCTAssertEqual(consent.shownCount, 1, "one card on screen")
        for client in sameName + [other, overflow] { client.helper.process.terminate() }
        let drained = await waitUntil(timeout: 10) { self.consent.queuedCount == 0 }
        XCTAssertTrue(drained, "questions go with their connections")
    }
}
