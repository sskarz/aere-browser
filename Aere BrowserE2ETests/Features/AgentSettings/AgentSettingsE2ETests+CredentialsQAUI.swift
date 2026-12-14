import AereAgentKit
@testable import Aere_Browser
import AppKit
import Foundation
import XCTest

/// (M18 Phase 4, credentials stream QA) The ChatGPT line through its real controls under rapid input. (Agents redesign
/// PR 1) Hostile keys and addresses go through "Your own keys": AgentSettingsE2ETests+KeysTable.swift.
extension AgentSettingsE2ETests {
    private func qaOpenSection() -> (window: NSWindow, section: AccountsBothPartsView) {
        let width = AereSettingsTabsView.pageWidth
        let section = AccountsBothPartsView(frame: NSRect(x: 0, y: 0, width: width, height: 100))
        section.frame = NSRect(x: 0, y: 0, width: width, height: section.height(forWidth: width))
        let window = NSWindow(contentRect: section.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = section
        window.orderBack(nil)
        section.layoutSubtreeIfNeeded()
        return (window, section)
    }

    private func qaID(_ id: String, _ part: String) -> String { "aere.settings.agents.account.\(id).\(part)" }

    private func qaStatus(_ id: String, _ window: NSWindow) -> String? { driver.findView(identifier: qaID(id, "status"), in: window)?.accessibilityHelp() }

    private func qaProblem(_ id: String, _ window: NSWindow) -> String {
        (driver.findView(identifier: qaID(id, "problem"), in: window) as? NSTextField)?.stringValue ?? ""
    }

    private func qaAllStrings(_ view: NSView) -> [String] {
        var strings: [String] = []
        func walk(_ view: NSView) {
            if let field = view as? NSTextField { strings.append(field.stringValue) }
            if let button = view as? NSButton { strings.append(button.title) }
            strings += [view.accessibilityLabel(), view.accessibilityHelp(), view.toolTip, view.accessibilityIdentifier(),
                        view.accessibilityPlaceholderValue()].compactMap { $0 }
            if let value = view.accessibilityValue() as? String { strings.append(value) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return strings
    }

    func testAccountsSectionUnderHostileAndRapidInput() async throws {
        let fixture = AgentOAuthFixture(server: fixtureServer)
        fixture.install()
        AgentCredentials.shared.resetForTests()
        AgentCredentials.shared.chatGPTConfig = fixture.chatGPTConfig
        let credentials = AgentCredentials.shared
        _ = try XCTUnwrap(credentials.target())
        let (window, section) = qaOpenSection()
        defer { section.onNeedsRelayout = nil; window.close() }
        try await scenario("Sign In / Cancel pressed in quick succession ends in a clean state with Codex's sign-in cancelled") {
            let file = try useFakeCodexAccount()
            AgentAccountsSectionView.codexRefreshInterval = 0
            defer { AgentAccountsSectionView.codexRefreshInterval = 5 }
            section.refresh()
            let ready = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(ready)
            credentials.openURL = { _ in }
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let waiting = await waitUntil(timeout: 5) { self.qaStatus("chatgpt", window) == "waiting" }
            XCTAssertTrue(waiting)
            let firstOpened = await waitUntil(timeout: 10) { credentials.openedURLs.count == 1 }
            XCTAssertTrue(firstOpened, "the browser was asked to open the sign-in")
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let back = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(back)
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let again = await waitUntil(timeout: 5) { self.qaStatus("chatgpt", window) == "waiting" }
            XCTAssertTrue(again)
            let opened = await waitUntil(timeout: 10) { credentials.openedURLs.count == 2 }
            XCTAssertTrue(opened)
            // The cancelled sign-in's page is gone (that Codex was ended), so a late visit signs nobody in.
            let first = credentials.openedURLs[0]
            let stale = await Task.detached { RawLoopback.get(port: UInt16(first.port ?? 0), target: "/oauth/authorize?\(first.query ?? "")") }.value
            XCTAssertNil(stale, "the cancelled sign-in's listener is gone")
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let finished = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(finished)
            XCTAssertEqual(qaProblem("chatgpt", window), "", "cancelling is not an error")
            XCTAssertNil(fakeCodexAccount(file))
        }

        try await scenario("a sign-in declined in the browser says so and leaves nobody signed in") {
            let file = try useFakeCodexAccount(login: "fail")
            credentials.openURL = { url in
                let session = URLSession(configuration: .ephemeral)
                Task.detached { _ = try? await session.data(from: url) }
            }
            XCTAssertTrue(driver.pressElement(identifier: qaID("chatgpt", "connect"), in: window))
            let shown = await waitUntil(timeout: 10) { !self.qaProblem("chatgpt", window).isEmpty }
            XCTAssertTrue(shown)
            XCTAssertEqual(qaProblem("chatgpt", window), "The sign-in didn't finish: access_denied")
            let settled = await waitUntil(timeout: 10) { self.qaStatus("chatgpt", window) == "notConnected" }
            XCTAssertTrue(settled)
            XCTAssertNil(fakeCodexAccount(file))
        }

        scenario("no view shows a token, refresh token or key after all of that") {
            for text in qaAllStrings(section) {
                XCTAssertFalse(text.contains("0123456789ABCDEF"))
                XCTAssertFalse(text.contains("replacement-key"))
                XCTAssertFalse(text.contains("access-1"))
            }
        }
    }
}
