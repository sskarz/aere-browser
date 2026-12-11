@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 3, socket-mcp) "<Agent> wants to use Aere": Allow once (this connection), Always (remembered, no card
/// next time), Deny, the 120 s timeout (shortened), the press guard, and one card shared by connections of one client.
/// (#1660) Always and the shared card need a Connect key; a client without one is unverified (marked, no Always).
extension AgentBridgeE2ETests {
    func testConsentOnceAlwaysDenyAndTimeout() async throws {
        try await startAgents()

        // Allow once: the call waits for the answer; an early press is ignored by the guard.
        AgentConsentCardView.answerGuardDelay = 0.6
        let first = try mcpClient()
        _ = await first.initialize(name: "Claude Code")
        let card = try await waitForConsentCard()
        let window = try XCTUnwrap(card.window)
        XCTAssertEqual(driver.findViews(identifier: "aere.agentConsentTitle", in: window).first.flatMap { ($0 as? NSTextField)?.stringValue },
                       "\u{201C}Claude Code\u{201D} (unverified name) wants to use Aere")
        XCTAssertFalse(card.isVerified)
        XCTAssertTrue(driver.findViews(identifier: "aere.agentConsent.always", in: window).allSatisfy(\.isHidden),
                      "no Always for a name nobody checked")
        XCTAssertFalse(window.firstResponder === card, "the card never takes the keyboard")
        let pending = first.send("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(first.helper.takeLine { "\($0["id"] ?? "")" == "\(pending)" }, "the call waits for the user")
        XCTAssertEqual(openSessionIDs, [], "no session before the answer")
        try await pressConsent("aere.agentConsent.once", waitPastGuard: false)
        XCTAssertEqual(card.ignoredPresses, 1, "a press in the first moment is ignored")
        XCTAssertNotNil(consent.shownCard, "still asking")
        try await Task.sleep(for: .milliseconds(650))
        try await pressConsent("aere.agentConsent.once")
        let answered = await first.response(pending)
        let result = try XCTUnwrap(answered?["result"] as? [String: Any])
        XCTAssertFalse(result.isToolError, result.resultText)
        XCTAssertEqual(openSessionIDs.count, 1)
        XCTAssertTrue(consent.allowedClients.isEmpty, "once is not remembered")
        AgentConsentCardView.answerGuardDelay = 0.05

        // Disconnect closes the session; the same client again is asked again.
        first.helper.closeInput()
        _ = await waitForExit(first.helper)
        _ = await waitUntil(timeout: 5) { self.openSessionIDs.isEmpty }
        XCTAssertEqual(openSessionIDs, [])
        // With its Connect key it is verified: the card offers Always.
        let key = useAgentKey(name: "Claude Code")
        let second = try mcpClient()
        _ = await second.initialize(name: "Something Else")
        let keyedCard = try await waitForConsentCard()
        XCTAssertTrue(keyedCard.isVerified)
        XCTAssertEqual(keyedCard.agentName, "Claude Code", "the key's name, not the one the client says")
        XCTAssertEqual(consent.shownCount, 2)
        try await pressConsent("aere.agentConsent.always")
        let secondCall = await second.call("tabs")
        XCTAssertEqual(secondCall?.isToolError, false)
        XCTAssertEqual(consent.allowedClients, [key.clientID: "Claude Code"], "Always is remembered under the key")

        // Remembered: a third connection gets no card.
        let third = try mcpClient()
        _ = await third.initialize(name: "Claude Code")
        let thirdCall = await third.call("tabs")
        XCTAssertEqual(thirdCall?.isToolError, false)
        XCTAssertEqual(consent.shownCount, 2, "no card for a client allowed always")
        XCTAssertNil(consent.shownCard)
        consent.forget(clientID: key.clientID)
        XCTAssertTrue(consent.allowedClients.isEmpty)
        agentToken = nil

        // Deny: every call is notAllowed, no session.
        let sessionsBefore = openSessionIDs.count
        let evil = try mcpClient()
        _ = await evil.initialize(name: "Evil\u{202E}Agent\u{200B}")
        let evilCard = try await waitForConsentCard()
        XCTAssertEqual(evilCard.agentName, "EvilAgent", "bidi / zero-width characters are dropped from the name")
        try await pressConsent("aere.agentConsent.deny")
        let denied = try required(await evil.call("read"))
        XCTAssertTrue(denied.isToolError)
        XCTAssertTrue(denied.resultText.hasPrefix("notAllowed:"), denied.resultText)
        let deniedAgain = try required(await evil.call("tabs"))
        XCTAssertTrue(deniedAgain.resultText.hasPrefix("notAllowed:"))
        XCTAssertEqual(openSessionIDs.count, sessionsBefore)

        // Two connections of one (keyed) client share one card.
        useAgentKey(name: "Gemini CLI")
        let twinA = try mcpClient()
        let twinB = try mcpClient()
        _ = await twinA.initialize(name: "Gemini CLI")
        _ = await twinB.initialize(name: "Gemini CLI")
        _ = try await waitForConsentCard()
        let shownBefore = consent.shownCount
        let callA = twinA.send("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        let callB = twinB.send("tools/call", ["name": "tabs", "arguments": [:] as [String: Any]])
        try await pressConsent("aere.agentConsent.once")
        let replyA = await twinA.response(callA)
        let replyB = await twinB.response(callB)
        XCTAssertEqual((replyA?["result"] as? [String: Any])?.isToolError, false)
        XCTAssertEqual((replyB?["result"] as? [String: Any])?.isToolError, false)
        XCTAssertEqual(consent.shownCount, shownBefore, "one card for both")
        XCTAssertNil(consent.shownCard)
        agentToken = nil

        // Unanswered → deny after the timeout.
        AgentBridgeConsent.answerTimeout = 0.5
        let slow = try mcpClient()
        _ = await slow.initialize(name: "Cursor")
        _ = try await waitForConsentCard()
        let timedOut = try required(await slow.call("tabs", timeout: 10))
        XCTAssertTrue(timedOut.resultText.hasPrefix("notAllowed:"), timedOut.resultText)
        XCTAssertNil(consent.shownCard, "the card goes")
        XCTAssertEqual(consent.answers.last?.name, "Cursor")
        XCTAssertEqual(consent.answers.last?.answer, .deny)

        // Agents off while a card waits: deny, the card goes.
        AgentBridgeConsent.answerTimeout = 120
        let late = try mcpClient()
        _ = await late.initialize(name: "Antigravity")
        _ = try await waitForConsentCard()
        AereSettings.shared.setAgentsEnabled(false)
        XCTAssertNil(consent.shownCard)
        let lateCode = await waitForExit(late.helper)
        XCTAssertEqual(lateCode, 0)
    }
}
