@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// (M18 Phase 1) The agent driver on real pages from `LocalHTTPFixtureServer`: perception tests in
/// `AgentDriverE2ETests+Perception.swift`, actions in `AgentDriverE2ETests+Actions.swift`. Fixtures (with their
/// critical elements) are in `Harness/AgentDriverFixtures.swift`.
@MainActor
final class AgentDriverE2ETests: AereE2ETestCase {
    var agentTabs: [WebKitTab] = []
    /// (Integration) Sessions' navigation gate is installed at launch and denies everything without a running
    /// session ("Safety isn't running"); the driver is policy-free, so its tests run without it.
    private var savedGate: (@MainActor (WebKitTab, AgentNavigationRequest) -> AgentNavigationDecision)?

    var agentDriver: AgentDriver { AgentDriver.shared }

    override func setUpWithError() throws {
        try super.setUpWithError()
        savedGate = AgentNavigationHooks.gate
        AgentNavigationHooks.gate = nil
        AgentDriverFixtures.register(on: fixtureServer)
    }

    override func tearDownWithError() throws {
        for tab in agentTabs { tab.state.agentControl = nil }
        agentTabs.removeAll()
        AgentDriver.shared.resetForTests()
        // Its window outlives the test, and the end of a session empties every window: the next test's page would find
        // no place in it.
        AgentOffscreenHost.shared.resetForTests()
        AgentNavigationHooks.gate = savedGate
        savedGate = nil
        try super.tearDownWithError()
    }

    func control() -> AgentControlState {
        AgentControlState(sessionID: AgentSessionID(rawValue: "driver-test"), agentName: "Test Agent", colorHex: "#C0392B")
    }

    /// Opens `path`, puts the tab under agent control and attaches the driver before the page loads (as a session
    /// does for its own tabs), then waits for the page and its frames' hellos.
    func openAgentTab(_ fixture: AgentDriverFixture) async throws -> WebKitTab {
        let tab = try await openAgentTab(path: fixture.path, title: fixture.title, frames: fixture.frames)
        return tab
    }

    func openAgentTab(path: String, title: String?, frames: Int = 0, timeout: TimeInterval = 15) async throws -> WebKitTab {
        let opened = try await openTabAndWait(fixtureURL("/agents-blank"))
        let tab = try XCTUnwrap(opened as? WebKitTab)
        tab.state.agentControl = control()
        agentTabs.append(tab)
        try await agentDriver.attach(AgentTabID(tab.id))
        tab.load(fixtureURL(path))
        let loaded = await waitForLoad(of: tab, title: title, timeout: timeout)
        XCTAssertTrue(loaded, "\(path) loaded")
        let helloed = await waitUntil(timeout: 5) {
            (self.agentDriver.state(of: tab)?.frames.count ?? 0) >= frames
        }
        XCTAssertTrue(helloed, "\(frames) frame(s) said hello for \(path)")
        return tab
    }

    func id(_ tab: WebKitTab) -> AgentTabID { AgentTabID(tab.id) }

    /// Runs JS in the agent world of the main frame (test probe).
    func agentWorld(_ js: String, in tab: WebKitTab) async throws -> Any? {
        try await agentDriver.evaluate(js, in: tab)
    }

    /// The refs (`b7`, `f2t4`, `L12`…) in a snapshot text, in order.
    func refs(in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "(?<![A-Za-z0-9])(?:f\\d+)?[abtcrsomgLxdhie]\\d+(?![A-Za-z0-9])")
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// The ref on the first line containing `needle` (a diff's removed `- ` lines are skipped).
    func ref(of needle: String, in text: String) -> AgentRef? {
        for line in text.split(separator: "\n") where line.contains(needle) && !line.hasPrefix("- ") {
            if let first = refs(in: String(line)).first { return AgentRef(rawValue: first) }
        }
        return nil
    }
}
