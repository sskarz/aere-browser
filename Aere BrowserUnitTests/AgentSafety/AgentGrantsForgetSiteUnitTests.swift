@testable import Aere_Browser
import Foundation
import XCTest

/// (Cleanup review) Forget This Site drops a lent tab's emptied grant map, so the tab no longer reads as holding grants.
@MainActor
final class AgentGrantsForgetSiteUnitTests: XCTestCase {
    private final class Session: AgentSessionContext {
        let id = AgentSessionID(rawValue: UUID().uuidString), taskID = UUID(), usesSignedInSessions = false
        let agent = AgentIdentity(displayName: "Unit", clientID: "unit", kind: .mcp)
        let profileID = UUID()
    }

    func testForgettingTheOnlySiteOfALentTabDropsItsGrants() {
        let grants = AgentGrants(), session = Session(), lentTab = UUID()
        grants.add(origin: "https://shop.example", level: .act, scope: .session, session: session, lentTab: lentTab)
        XCTAssertTrue(grants.holdsLentGrants(lentTab, session: session.id))

        grants.forgetSite("shop.example", profileID: session.profileID, agentProfileID: nil, sessions: [session])
        XCTAssertFalse(grants.holdsLentGrants(lentTab, session: session.id), "an emptied lent tab holds no grants")
    }

    func testForgettingOneSiteKeepsTheLentTabsOtherGrants() {
        let grants = AgentGrants(), session = Session(), lentTab = UUID()
        grants.add(origin: "https://shop.example", level: .act, scope: .session, session: session, lentTab: lentTab)
        grants.add(origin: "https://other.example", level: .read, scope: .session, session: session, lentTab: lentTab)

        grants.forgetSite("shop.example", profileID: session.profileID, agentProfileID: nil, sessions: [session])
        XCTAssertTrue(grants.holdsLentGrants(lentTab, session: session.id))
        XCTAssertEqual(grants.grantedOrigins(session: session, lentTab: lentTab), ["https://other.example"])
    }
}
