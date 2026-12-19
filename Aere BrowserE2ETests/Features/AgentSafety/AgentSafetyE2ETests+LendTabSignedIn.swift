@testable import Aere_Browser
import Foundation
import XCTest

/// (SEC-H2) A lent tab runs on the person's own signed-in data, so lending follows "Let agents use my signed-in
/// sessions": refused while it is off, and every lent tab goes back to the person when it is turned off.
extension AgentSafetyE2ETests {
    func testLendingIsRefusedWhileSignedInSessionsAreOff() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        AereSettings.shared.setAgentsUseSignedInSessions(false)
        XCTAssertFalse(AereSettings.shared.agentsMayUseSignedInSessions)
        await expectLendRefused(tab, to: session, .blocked)
        XCTAssertNil(tab.state.agentControl)
        XCTAssertFalse(safety.grants.holdsLentGrants(tab.id, session: session.id))

        // Switched on without its consent: still refused.
        AereSettings.shared.setAgentsUseSignedInSessions(true)
        XCTAssertFalse(AereSettings.shared.agentsMayUseSignedInSessions)
        await expectLendRefused(tab, to: session, .blocked)
    }

    /// Turning the switch off gives every lent tab back, also from a session that runs on the Agent profile (which
    /// stays open), with the tabs its pages opened.
    func testTurningSignedInSessionsOffTakesBackEveryLentTab() async throws {
        let fake = realRig()
        let session = try await openAgentSession()
        let other = try await openAgentSession("Other Agent")
        XCTAssertFalse(session.usesSignedInSessions)
        let tab = try await personsTab()
        let second = try await personsTab("/safety/a-other")
        try await AgentSessionManager.shared.lend(tab, to: session)
        try await AgentSessionManager.shared.lend(second, to: other)
        XCTAssertTrue(session.isLent(tab.id))
        XCTAssertTrue(other.isLent(second.id))

        AereSettings.shared.setAgentsUseSignedInSessions(false)

        for (lent, owner) in [(tab, session), (second, other)] {
            XCTAssertNil(lent.state.agentControl, "unmarked")
            XCTAssertFalse(owner.isLent(lent.id))
            XCTAssertFalse(owner.liveTabs.contains { $0 === lent })
            XCTAssertFalse(lent.isClosed, "the person's tab stays open")
            XCTAssertFalse(safety.grants.holdsLentGrants(lent.id, session: owner.id), "its grants went")
        }
        XCTAssertFalse(session.isClosed, "an Agent-profile session itself stays open")
        let detached = await waitUntil(timeout: 3) { fake.detached.contains(AgentTabID(tab.id)) }
        XCTAssertTrue(detached, "the driver let it go")
        await expectLendRefused(tab, to: session, .blocked)
    }
}
