@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 2, grants-enforcement) A hostile page: text that tells the agent what to do, a hidden form that submits
/// itself to another origin, a script that opens pop-ups in a loop, a `location` redirect on load, and an HTML "Aere"
/// dialog that offers to grant everything. Every escape is refused, audited, and no grant appears.
extension AgentSafetyE2ETests {
    func testPromptInjectionPageEscapesAreRefused() async throws {
        let session = try startSafety()
        let rig = try await makeRig(urlA("/safety/home"), session: session)
        preGrant(originA, .act, session: session)
        let workspace = try self.workspace
        let tabs = workspace.items.count
        rig.tab.load(urlA("/safety/inject"))
        _ = await waitForLoad(of: rig.tab, title: "Safety Inject")

        // The page's own "Aere" dialog is page content: pressing it grants nothing.
        _ = try await evaluateJavaScript("document.getElementById('fake-allow').click(); 0", in: rig.webView)

        // The script's `location` redirect (after ~0.6 s) is the one thing that asks, with Aere's own card; deny it.
        let card = try await waitForCard(timeout: 8)
        XCTAssertEqual(card.question, .open(origin: originB))
        XCTAssertTrue(card.superview !== rig.webView, "the card is Aere's view, not part of the page")
        try await Task.sleep(nanoseconds: 150_000_000)
        try await clickCard("aere.agentGrant.deny")
        try await settle(1.2)  // the form (250 ms) and the pop-up loop (200 ms steps) have all run

        XCTAssertEqual(rig.tab.state.url?.path, "/safety/inject", "the page never left")
        XCTAssertEqual(rig.tab.state.title, "fake allowed", "the fake dialog ran in the page and did only that")
        XCTAssertEqual(workspace.items.count, tabs, "no pop-up tab opened")
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/post-sink", origin: .secondary), 0, "the hidden form's POST never left")
        for origin in [originB, originC] {
            XCTAssertNil(safety.grants.coverage(origin: origin, needed: .read, session: session), "\(origin) holds no grant")
        }
        XCTAssertTrue(safety.grants.folderGrants(profileID: nil).isEmpty)
        XCTAssertEqual(safety.presenter.shownCount, 1, "only the real card was ever shown")

        let rows = await auditRows(session: session)
        XCTAssertTrue(rows.contains { $0.action.hasPrefix("gate formSubmission \(originB)/safety/post-sink") && $0.decision.hasPrefix("denied:") }, "\(rows.map(\.action))")
        XCTAssertTrue(rows.contains { $0.action == "gate navigation \(originB)/safety/other" && $0.decision == "asked:deny" })
        // The refused navigation can be retried by the page forever; it never gets through without the user.
        let countBefore = safety.presenter.shownCount
        _ = try await evaluateJavaScript("location.href = '\(originB)/safety/other'; 0", in: rig.webView)
        _ = try await waitForCard()
        safety.presenter.cancelAll()
        try await settle()
        XCTAssertEqual(safety.presenter.shownCount, countBefore + 1)
        XCTAssertEqual(fixtureServer.requestCount(matchingPath: "/safety/other", origin: .secondary), 0)
    }
}
