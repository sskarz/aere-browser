@testable import Aere_Browser
import AppKit
import Foundation
import WebKit
import XCTest

/// What a session test needs: the fake driver and checker (put into the app's slots, restored afterwards) and the
/// fixture pages.
@MainActor
final class AgentRig {
    let driver = FakeAgentDriver()
    let checker = FakeSafetyChecker()
    private let savedDriver = AgentServices.shared.driver
    private let savedChecker = AgentSafetyServices.checker
    private let savedGate = AgentNavigationHooks.gate

    init() {
        AgentServices.shared.driver = driver
        AgentSafetyServices.checker = checker
        // These tests exercise sessions against a fake checker that grants nothing, so the real navigation gate (which
        // would wait for a grant card on every first load) is off for them. The integration tests use the real one.
        AgentNavigationHooks.gate = nil
    }

    func restore() {
        AgentNavigationHooks.gate = savedGate
        AgentServices.shared.driver = savedDriver
        AgentSafetyServices.checker = savedChecker
    }
}

extension AgentSafetyE2ETests {
    /// Registers the pages, puts the fakes in place, sets the hooks again (other classes clear them) and switches Agents
    /// on. `agentsOn: false` leaves the master switch off.
    func makeRig(agentsOn: Bool = true) -> AgentRig {
        fixtureServer.registerRoute("/agents/page") { _ in
            .html("""
            <!doctype html><html><head><title>Agent Page</title></head><body>
            <button data-ref="b7" style="width:200px;height:60px" onclick="document.title='Clicked'">Go</button>
            <button data-ref="c1" onclick="document.cookie='agentcookie=1; path=/'; document.title='Cookie set'">Cookie</button>
            <p>Hello agents.</p></body></html>
            """)
        }
        fixtureServer.registerRoute("/agents/other") { _ in
            .html("<!doctype html><html><head><title>Agent Other</title></head><body><p>Other.</p></body></html>")
        }
        AgentSessionManager.resetForTests()
        let rig = AgentRig()
        addTeardownBlock { MainActor.assumeIsolated { rig.restore() } }
        if agentsOn { AereSettings.shared.setAgentsEnabled(true) }
        return rig
    }

    func openAgentSession(_ name: String = "Test Agent") async throws -> AgentSession {
        let provider = try XCTUnwrap(AgentServices.shared.sessions, "sessions are installed")
        let handle = try await provider.openSession(for: .test(name))
        return try XCTUnwrap(handle as? AgentSession)
    }

    /// Opens a new agent tab on a fixture page and waits until the marking is up.
    @discardableResult
    func navigateAgent(_ session: AgentSession, _ path: String = "/agents/page", newTab: Bool = true) async throws -> WebKitTab {
        _ = try await session.navigate(fixtureURL(path).absoluteString, tab: nil, newTab: newTab)
        return try XCTUnwrap(session.liveTabs.last)
    }

    var agentWindowController: BrowserWindowController? { AgentSessionManager.shared.windows.controllers.first }

    func agentWindow() throws -> NSWindow { try XCTUnwrap(agentWindowController?.window, "the agent window is open") }

    func pressChip(_ identifier: String) throws {
        let window = try agentWindow()
        XCTAssertTrue(driver.pressElement(identifier: identifier, in: window), "pressed \(identifier)")
    }

    func escapeEvent(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                       isARepeat: false, keyCode: 53))
    }

    /// A real click on the middle of the tab's web view (the way a person's press arrives).
    func clickPage(_ tab: WebKitTab) throws {
        let webView = try XCTUnwrap(tab.webView)
        webView.window?.layoutIfNeeded()
        let point = webView.convert(NSPoint(x: webView.bounds.midX, y: webView.bounds.midY), to: nil)
        driver.clickDirectly(webView, at: point)
    }

    func expectAgentError(_ code: AgentError.Code, file: StaticString = #filePath, line: UInt = #line,
                          _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("expected \(code)", file: file, line: line)
        } catch let error as AgentError {
            XCTAssertEqual(error.code, code, "\(error)", file: file, line: line)
        } catch {
            XCTFail("expected AgentError \(code), got \(error)", file: file, line: line)
        }
    }

    func slotViews(_ identifier: String, in window: NSWindow) -> [NSView] { driver.findViews(identifier: identifier, in: window) }
}
