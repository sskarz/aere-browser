@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11, adversarial QA of the runtime fixes, #1693–#1694, #1703–#1709) Real sessions + real
/// safety + the REAL driver: input hosting (#1650) against everything that can move a web view out of its window in the
/// middle of an action, and what the off-screen host keeps after a session ends.
extension AgentSafetyE2ETests {
    /// (#1693) Session A's click is under way when session B's action hosts B's tab in the agent window (the two
    /// sessions' calls interleave at every await): A's web view left the window, and `AgentInput` dropped A's real
    /// click without a word (no window, no event), so the reply said "ok click" for a click that never happened.
    func testQAReviewClickLandsWhenAnotherSessionTakesTheAgentWindowMidAction() async throws {
        realDriverRig()
        let first = try await openAgentSession("Claude Code")
        let second = try await openAgentSession("Codex")
        let tabA = try await driveTab(first)
        let tabB = try await driveTab(second)
        let changeA = try await driveRef("button", "Change", in: tabA)
        _ = try await first.perform(driveStep(.click, tab: tabA, ref: changeA))  // A is hosted (selected) once
        XCTAssertNotNil(tabA.webView?.window)
        var stolen = false
        AgentDriveGuard.beforeCheck = { checkpoint, checked in
            guard checkpoint == "click", checked === tabA, !stolen else { return }
            stolen = true
            AgentInputHosting.host(tabB)  // what B's action does at its start
        }
        _ = try await pageString(tabA, "document.getElementById('out').textContent = 'start'")
        _ = try await first.perform(driveStep(.click, tab: tabA, ref: changeA))
        XCTAssertTrue(stolen)
        let outA = try await outText(tabA)
        XCTAssertTrue(outA.hasPrefix("changed"), "A's click reached A's page: \(outA)")
        let outB = try await outText(tabB)
        XCTAssertEqual(outB, "start", "B's page got nothing")
        let agentKey = try agentWindow().isKeyWindow
        XCTAssertFalse(agentKey, "the agent window never became key")
    }

    /// (#1693) The user selects another tab in the agent window while the agent types: the last key and Enter went to
    /// a web view with no window and were dropped ("hell", no submit). They now land in A's page (hosted again right
    /// before each real event); the user's selection is the agent window's business, B's page gets nothing.
    func testQAReviewTypingLandsWhenTheAgentWindowSelectsAnotherTabMidAction() async throws {
        realDriverRig()
        let first = try await openAgentSession("Claude Code")
        let second = try await openAgentSession("Codex")
        let tabA = try await driveTab(first)
        let tabB = try await driveTab(second)
        let query = try await driveRef("textbox", "Query", in: tabA)
        var switched = 0
        AgentDriveGuard.beforeCheck = { [weak self] checkpoint, checked in
            guard checked === tabA, checkpoint == "type.key" || checkpoint == "type.submit" else { return }
            switched += 1
            self?.agentWindowController?.selectTab(id: tabB.id)
        }
        var type = driveStep(.type, tab: tabA, ref: query, text: "hello")
        type.submit = true
        _ = try await first.perform(type)
        XCTAssertEqual(switched, 2)
        let submitted = await waitUntil(timeout: 5) { tabA.state.title == "Sent" }
        XCTAssertTrue(submitted, "Enter reached A's form")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/agents/drive/sent"), 1)
        XCTAssertTrue(tabA.state.url?.query?.contains("q=hello") == true, "all five letters: \(tabA.state.url?.absoluteString ?? "")")
        let valueB = try await pageString(tabB, "document.querySelector('[name=q]').value")
        XCTAssertEqual(valueB, "", "B's field got nothing")
    }

    /// (#1694) A signed-in session acted (its tab hosted off screen), then ended: the user's tab's web view stayed in the
    /// off-screen window, which is on the window list, so WebKit kept treating the page as visible (timers, frames,
    /// media) with occlusion detection off, for as long as Aere ran.
    func testQAReviewEndedSessionLeavesNoWebViewInTheOffscreenHost() async throws {
        realDriverRig()
        AereSettings.shared.setAgentsUseSignedInSessions(true, consentAt: Date())
        addTeardownBlock { @MainActor in AereSettings.shared.setAgentsUseSignedInSessions(false) }
        let session = try await openAgentSession("Claude Code")
        XCTAssertTrue(session.usesSignedInSessions)
        let tab = try await driveTab(session)
        let change = try await driveRef("button", "Change", in: tab)
        _ = try await session.perform(driveStep(.click, tab: tab, ref: change))
        let webView = try XCTUnwrap(tab.webView)
        XCTAssertTrue(AgentOffscreenHost.shared.hostedView === webView, "hosted off screen for the click")
        XCTAssertEqual(webView.window?.identifier?.rawValue, "aere.agentOffscreenHost")
        session.close()
        XCTAssertFalse(tab.isClosed, "the user's tab stays")
        XCTAssertNil(tab.webView?.window, "the user's tab left the off-screen window with the session")
        XCTAssertNil(AgentOffscreenHost.shared.hostedView?.window)
    }
}
