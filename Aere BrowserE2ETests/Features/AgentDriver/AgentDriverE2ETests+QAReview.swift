@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (Review round 2026-12-11, adversarial QA of the runtime fixes, #1693–#1694, #1703–#1709) The REAL driver on real
/// pages: console lines logged as a page leaves are kept (batching, #1698), the speculative snapshot isn't served after
/// a change the idle observer couldn't see (#1699), and the event-driven waits leave no observation registrations
/// behind on a tab whose watched state never changes (#1647).
extension AgentDriverE2ETests {
    func registerQAReviewRoutes() {
        fixtureServer.registerRoute("/agent/qa-leave") { _ in
            .html("""
            <!doctype html><html><head><title>QA Leave</title></head><body>
            <button onclick="console.log('logged before leaving'); location.href = '/agent/qa-left';">Leave</button>
            <script>window.addEventListener('pagehide', function () { console.log('logged in pagehide'); });</script>
            </body></html>
            """)
        }
        fixtureServer.registerRoute("/agent/qa-left") { _ in
            .html("<!doctype html><html><head><title>QA Left</title></head><body><p>Left.</p></body></html>")
        }
    }

    /// (#1703) A page that logs and then leaves (or logs in its `pagehide` handler): the batched lines were still
    /// waiting for their 60 ms timer when the document went, so the `console` tool never saw them.
    func testQAReviewConsoleLinesLoggedAsThePageLeavesAreKept() async throws {
        registerQAReviewRoutes()
        AereSettings.shared.setAgentsConsoleCapture(true)
        let tab = try await openActTab("/agent/qa-leave", title: "QA Leave")
        let text = try await overview(tab)
        _ = try await agentDriver.click(id(tab), ref: try actRef("button \"Leave\"", in: text))
        _ = await waitForLoad(of: tab, title: "QA Left", timeout: 10)
        var lines: [String] = []
        let deadline = Date().addingTimeInterval(3)
        repeat {
            lines = try await agentDriver.console(id(tab), since: nil).entries.map(\.text)
            if lines.contains("logged in pagehide") { break }
            try await Task.sleep(for: .milliseconds(50))
        } while Date() < deadline
        XCTAssertTrue(lines.contains("logged before leaving"), "the line logged right before the navigation: \(lines)")
        XCTAssertTrue(lines.contains("logged in pagehide"), "the line logged while the page was hidden: \(lines)")
    }

    /// (#1704) A change lands between an action's settle and its fingerprint: the idle observer notes it and
    /// disconnects, so the fingerprint the speculative snapshot keeps was taken while nothing watched. A later change
    /// then went unseen and the next overview `read` answered from the old snapshot.
    func testQAReviewSpeculativeReadAfterAnUnwatchedChange() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let count = try actRef("button \"Count\"", in: text)
        // The page changes once right before the action's fingerprint is taken (as a page timer could).
        _ = try await agentWorld("""
        const real = globalThis.__aereAgentActions;
        let once = true;
        const fingerprint = () => {
          if (!once) return real.fingerprint();
          once = false;
          document.body.appendChild(document.createElement('i')).textContent = 'tick';
          return new Promise((resolve) => setTimeout(() => resolve(real.fingerprint()), 0));
        };
        Object.defineProperty(globalThis, '__aereAgentActions', { value: Object.freeze(Object.assign({}, real, { fingerprint })),
          configurable: true, enumerable: false, writable: false });
        return true;
        """, in: tab)
        _ = try await agentDriver.click(id(tab), ref: count)
        let watching = try await agentWorld("return globalThis.__aereAgentActions.watching()", in: tab) as? String
        print("QA-REVIEW observer after the action: \(watching ?? "nil")")
        _ = try await pageValue("document.body.appendChild(document.createElement('p')).textContent = 'Changed later'; 0", in: tab)
        let after = try await overview(tab)
        XCTAssertFalse(agentDriver.lastReadWasSpeculative, "the page changed after the action")
        XCTAssertTrue(after.contains("Changed later"), "the read shows the change:\n\(after)")
    }

    /// (#1705) Every event-driven wait (a settle, a raced page call) armed one `withObservationTracking` on the tab's
    /// state; ending the wait didn't remove it, so on a page whose loading / address / dialog never change they piled
    /// up (one or more per action) until the next navigation fired them all at once.
    func testQAReviewWaitsLeaveNoObservationsBehind() async throws {
        let tab = try await openActTab()
        let text = try await overview(tab)
        let count = try actRef("button \"Count\"", in: text)
        _ = try await agentDriver.click(id(tab), ref: count)
        let before = AgentTabEvents.armedObservations
        for _ in 0..<30 { _ = try await agentDriver.click(id(tab), ref: count) }
        let after = AgentTabEvents.armedObservations
        print("QA-REVIEW armed observations: before=\(before) after 30 clicks=\(after)")
        XCTAssertLessThanOrEqual(after, max(before, 1) + 1, "waits that ended keep nothing armed (\(before) → \(after))")
        // Waits still wake on the state they watch: a click that navigates settles on the new page.
        tab.load(fixtureURL("/agent/act-next"))
        let loaded = await waitUntil(timeout: 8) { tab.state.url?.path == "/agent/act-next" && !tab.state.isLoading }
        XCTAssertTrue(loaded)
        _ = try await overview(tab)
    }

    /// (Idea that held, counted) Many waits cancelled by their caller (as Stop / an MCP cancel does) leave no wake-up,
    /// close callback or observation behind on the tab.
    func testQAReviewCancelledWaitsLeaveNothingBehind() async throws {
        let tab = try await openActTab()
        _ = try await overview(tab)
        let observationsBefore = AgentTabEvents.armedObservations
        for _ in 0..<20 {
            let call = Task { @MainActor in
                try await self.agentDriver.wait(self.id(tab), for: AgentWaitCondition(kind: .text, value: "Never on this page"),
                                                timeout: 20)
            }
            try await Task.sleep(for: .milliseconds(40))
            call.cancel()
            _ = try? await call.value
        }
        try await Task.sleep(for: .milliseconds(300))
        print("QA-REVIEW after 20 cancelled waits: waits=\(AgentTabEvents.waitCount(for: tab.id)) closeWatchers=\(tab.closeWatcherCount) observations=\(AgentTabEvents.armedObservations) (before \(observationsBefore))")
        XCTAssertEqual(AgentTabEvents.waitCount(for: tab.id), 0)
        XCTAssertEqual(tab.closeWatcherCount, 0)
        XCTAssertLessThanOrEqual(AgentTabEvents.armedObservations, max(observationsBefore, 1) + 1)
    }
}
