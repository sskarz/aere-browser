@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 3, socket-mcp) `aere <command>` through the real helper: one session per calling program kept across
/// invocations, the same text as MCP, files read by the helper (never by Aere), --json, screenshots to a file, exit codes.
extension AgentBridgeE2ETests {
    func testCommandLine() async throws {
        try await startAgents()
        try await grantFixtureOrigin()

        // The first command asks; Allow once covers this agent's command-line session (its Connect key's; later
        // invocations with the key ask nothing).
        useAgentKey(name: "Aere Browser Dev (aere command line)", via: "cli")
        let firstRun = try launchHelper(["tabs"])
        firstRun.closeInput()
        let card = try await waitForConsentCard()
        XCTAssertEqual(card.agentName, "Aere Browser Dev (aere command line)")
        XCTAssertTrue(card.isVerified)
        try await pressConsent("aere.agentConsent.once")
        let firstCode = await waitForExit(firstRun, timeout: 30)
        XCTAssertEqual(firstCode, 0, firstRun.stderrText)
        XCTAssertTrue(firstRun.stdoutText.contains("tabs: none yet"), firstRun.stdoutText)
        let sessionID = try XCTUnwrap(AgentBridgeCLI.shared.sessionIDs[cliClientID])
        XCTAssertEqual(AgentServices.shared.sessions?.openSessionIDs, [sessionID])

        let navigate = try await runCLI(["navigate", fixtureURL("/bridge/page").absoluteString])
        XCTAssertEqual(navigate.code, 0, navigate.stderr)
        XCTAssertTrue(navigate.stdout.hasPrefix("ok navigate"), navigate.stdout)
        XCTAssertEqual(consent.shownCount, 1, "the same session: no second card")
        XCTAssertEqual(AgentBridgeCLI.shared.sessionIDs[cliClientID], sessionID)

        let read = try await runCLI(["read"])
        XCTAssertEqual(read.code, 0, read.stderr)
        XCTAssertTrue(read.stdout.contains("<untrusted nonce=\""), read.stdout)
        XCTAssertTrue(read.stdout.contains(BridgeFakeDriver.injection))

        let click = try await runCLI(["click", "b7"])
        XCTAssertEqual(click.code, 0, click.stderr)
        XCTAssertTrue(click.stdout.hasPrefix("ok click b7"), click.stdout)

        let steps = #"{"steps":[{"tool":"click","ref":"b7"},{"tool":"type","ref":"t2","text":"hello","submit":true}]}"#
        try steps.write(to: tempHome.appendingPathComponent("steps.json"), atomically: true, encoding: .utf8)
        let batch = try await runCLI(["batch", "steps.json"])
        XCTAssertEqual(batch.code, 0, batch.stderr)
        XCTAssertTrue(batch.stdout.hasPrefix("ok batch 2 steps"), batch.stdout)
        XCTAssertTrue(fake.completed.contains("batch click,type"))
        let stdinBatch = try await runCLI(["batch", "-"], stdin: #"[{"tool":"key","key":"Escape"}]"#)
        XCTAssertEqual(stdinBatch.code, 0, stdinBatch.stderr)
        XCTAssertTrue(fake.completed.contains("batch key"))

        // run: refused by safety until the user allows it for this session.
        try "document.title".write(to: tempHome.appendingPathComponent("script.js"), atomically: true, encoding: .utf8)
        let refused = try await runCLI(["run", "script.js"])
        XCTAssertEqual(refused.code, 1)
        XCTAssertTrue(refused.stderr.hasPrefix("blocked:"), refused.stderr)
        AgentSafety.setRunAllowed(true, for: sessionID)
        let ran = try await runCLI(["run", "script.js"])
        XCTAssertEqual(ran.code, 0, ran.stderr)
        XCTAssertTrue(ran.stdout.contains("ran 14 characters"), ran.stdout)

        // --json: the raw AgentToolResult.
        let json = try await runCLI(["read", "--json"])
        XCTAssertEqual(json.code, 0, json.stderr)
        let decoded = try JSONDecoder().decode(AgentToolResult.self, from: Data(json.stdout.utf8))
        guard case .snapshot(let snapshot) = decoded else { return XCTFail("a snapshot: \(json.stdout)") }
        XCTAssertEqual(snapshot.revision, 3)

        // Screenshot to a file (and the default name).
        let shot = try await runCLI(["screenshot", "--boxes", "--out", "shot.png"])
        XCTAssertEqual(shot.code, 0, shot.stderr)
        XCTAssertEqual(try Data(contentsOf: tempHome.appendingPathComponent("shot.png")), fake.png)
        XCTAssertTrue(shot.stdout.contains("[1] b7"), shot.stdout)
        let defaultShot = try await runCLI(["screenshot"])
        XCTAssertEqual(defaultShot.code, 0, defaultShot.stderr)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempHome.appendingPathComponent("aere-screenshot-1.png").path))

        // Tool errors exit 1; usage errors 64 (nothing reaches the session).
        fake.failNext["click"] = AgentError(code: .staleRef, message: "b7 is from an older page.", nextStep: "Read again.")
        let stale = try await runCLI(["click", "b7"])
        XCTAssertEqual(stale.code, 1)
        XCTAssertEqual(stale.stderr.trimmingCharacters(in: .whitespacesAndNewlines), "staleRef: b7 is from an older page. Next: Read again.")
        let callsBefore = fake.calls.count
        let usage = try await runCLI(["click"])
        XCTAssertEqual(usage.code, 64)
        XCTAssertTrue(usage.stderr.contains("click needs a ref"), usage.stderr)
        let bogus = try await runCLI(["teleport", "home"])
        XCTAssertEqual(bogus.code, 64)
        XCTAssertEqual(fake.calls.count, callsBefore)

        // close ends the session; the next command asks again, and Deny is exit 2.
        let close = try await runCLI(["close"])
        XCTAssertEqual(close.code, 0)
        XCTAssertNil(AgentBridgeCLI.shared.sessionIDs[cliClientID])
        XCTAssertEqual(openSessionIDs, [])
        let askedAgain = try launchHelper(["tabs"])
        askedAgain.closeInput()
        _ = try await waitForConsentCard()
        XCTAssertEqual(consent.shownCount, 2)
        try await pressConsent("aere.agentConsent.deny")
        let deniedCode = await waitForExit(askedAgain, timeout: 30)
        XCTAssertEqual(deniedCode, 2)
        XCTAssertTrue(askedAgain.stderrText.hasPrefix("notAllowed:"), askedAgain.stderrText)

        // Agents off: the helper can't reach Aere (exit 3 without launching, here).
        AereSettings.shared.setAgentsEnabled(false)
        let off = try await runCLI(["tabs"], env: environment(["AERE_HELPER_NO_LAUNCH": "1"]))
        XCTAssertEqual(off.code, 3)
    }

    /// Idle command-line sessions end after the idle time (shortened).
    func testCommandLineSessionExpires() async throws {
        try await startAgents()
        allowAlways(cliClientID, name: "Aere Browser Dev (aere command line)")
        AgentBridgeCLI.idleTimeout = 0.6
        let tabs = try await runCLI(["tabs"])
        XCTAssertEqual(tabs.code, 0, tabs.stderr)
        XCTAssertEqual(openSessionIDs.count, 1)
        let expired = await waitUntil(timeout: 5) { self.openSessionIDs.isEmpty }
        XCTAssertTrue(expired, "the idle session was closed")
        XCTAssertNil(AgentBridgeCLI.shared.sessionIDs[cliClientID])
    }
}
