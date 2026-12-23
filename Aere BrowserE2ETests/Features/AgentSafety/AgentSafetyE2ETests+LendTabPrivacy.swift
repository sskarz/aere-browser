@testable import Aere_Browser
import Foundation
import XCTest

/// (SEC-H1) `tabs` on a tab the person lent: the full address and title only while the session may read the page.
/// While the person browses it themselves, or the session holds no read on its origin for that tab, the agent sees the
/// origin alone (no path, query or fragment) and a fixed title, never the page's.
extension AgentSafetyE2ETests {
    private func lentEntry(_ session: AgentSession, _ tab: WebKitTab) async throws -> AgentTabSummary {
        let listed = try await session.tabs()
        return try XCTUnwrap(listed.first { $0.tab == AgentTabID(tab.id) }, "the lent tab is listed")
    }

    private func assertNothingLeaks(_ entry: AgentTabSummary, file: StaticString = #filePath, line: UInt = #line) {
        for text in [entry.url ?? "", entry.title] {
            for secret in ["SECRET-QUERY", "SECRET-FRAGMENT", "/safety", "Safety Home", "Safety Other", "?", "#"] {
                XCTAssertFalse(text.contains(secret), "\"\(text)\" leaks \"\(secret)\"", file: file, line: line)
            }
        }
    }

    func testTabsShowsOnlyTheOriginOfALentTabThePersonIsBrowsing() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab("/safety/home?token=SECRET-QUERY#SECRET-FRAGMENT")
        try await AgentSessionManager.shared.lend(tab, to: session)

        // Lent and readable (read on its origin for the lent tab): listed as it is.
        var entry = try await lentEntry(session, tab)
        XCTAssertEqual(entry.title, "Safety Home")
        XCTAssertEqual(entry.url?.contains("SECRET-QUERY"), true)

        // The person takes it over: origin and the fixed title only.
        AgentSessionManager.shared.takeOver(tab: tab.id)
        XCTAssertTrue(safety.isPersonBrowsing(tab))
        entry = try await lentEntry(session, tab)
        XCTAssertEqual(entry.url, originA)
        XCTAssertEqual(entry.title, AgentSession.lentTabInUseTitle)
        XCTAssertEqual(entry.title, "Your tab (in use by you)")
        assertNothingLeaks(entry)

        // Given back: the agent may read it again, so it is listed in full.
        AgentSessionManager.shared.giveBack(tab: tab.id)
        entry = try await lentEntry(session, tab)
        XCTAssertEqual(entry.title, "Safety Home")
    }

    /// The person browses their lent tab to another site, then gives it back: the session holds no read there, so the
    /// tab is still listed by origin only (and while they browse, as in use by them).
    func testTabsHidesALentTabsPageTheSessionCantRead() async throws {
        _ = realRig()
        let session = try await openAgentSession()
        let tab = try await personsTab()
        try await AgentSessionManager.shared.lend(tab, to: session)
        let webView = try XCTUnwrap(tab.webView)

        let clicked = try await clickElement("#toB", in: webView)
        XCTAssertTrue(clicked)
        let loaded = await waitUntil(timeout: 8) { tab.state.title == "Safety Other" }
        XCTAssertTrue(loaded)
        var entry = try await lentEntry(session, tab)
        XCTAssertEqual(entry.url, originB)
        XCTAssertEqual(entry.title, AgentSession.lentTabInUseTitle)
        assertNothingLeaks(entry)

        AgentSessionManager.shared.giveBack(tab: tab.id)
        XCTAssertNil(safety.grants.coverage(origin: originB, needed: .read, session: session, lentTab: tab.id))
        entry = try await lentEntry(session, tab)
        XCTAssertEqual(entry.url, originB)
        XCTAssertEqual(entry.title, AgentSession.lentTabNotReadableTitle)
        assertNothingLeaks(entry)
    }
}
